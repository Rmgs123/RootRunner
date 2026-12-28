//! Файловый менеджер клиента: две панели, флешка, план и копирование. Правила живут в rootrunner-files,
//! чтение и запись — в rootrunner-core. Здесь их связывают с соединениями и готовят ответы для клиента.

use std::{
    collections::HashSet,
    sync::{Arc, Weak},
    time::{SystemTime, UNIX_EPOCH},
};

use futures_util::stream::{FuturesUnordered, StreamExt};
use rootrunner_core::files::{Courier, Fault, Store};
use rootrunner_files::{
    ApplyPageOutcome, AttemptId, BackOutcome, CarrierId, CarrierLimits, CarrierSource, DirStatus,
    DualPaneManager, EndpointLabels, EntryKind, InterruptReason, InterruptedDestChoice, JobStatus,
    PageRequest, PaneLimits, PaneSide, PlanConflict, PostInterruptAction, PreviewContent,
    PreviewErrorKind, PreviewState, ProfileId, ProjectId, ProjectRoot, RawName, RelPath, RootId,
    SortField, SortOrder, SortSpec, SpaceStatus, TransferFailureReason, TransferId, TransferJob,
    TransferLimits, TransferPlan, TransferQueue, UncertainReason, VirtualCarrier,
};
use serde_json::{Value, json};
use tokio::sync::Notify;

use crate::engine::{Engine, Shared, held};

/// Номер этого компьютера. У сохранённых серверов номера начинаются с единицы.
pub const HERE: u64 = 0;
/// Событие про копирование, а не про панель.
pub const COPYING: usize = 2;
const SIDES: [PaneSide; 2] = [PaneSide::Left, PaneSide::Right];
/// Столько файлов с вопросами показывает одно копирование.
const SHOWN: usize = 50;
const NO_LINK: &str = "Нет соединения с этим сервером";

type Trouble = &'static str;

pub struct Desk {
    panes: DualPaneManager,
    /// Номер последней просьбы открыть место. Опоздавший ответ прежней просьбы не нужен.
    asked: [u64; 2],
    /// Куда панель переходит прямо сейчас: машина, её подпись и путь.
    opening: [Option<(u64, String, String)>; 2],
    trouble: [Option<Trouble>; 2],
    carrier: VirtualCarrier,
    plan: Option<Plan>,
    copies: Vec<Copy>,
    last: u64,
}

struct Plan {
    side: usize,
    number: u64,
    state: Planned,
}

enum Planned {
    Asking,
    Refused(Trouble),
    Ready {
        plan: Box<TransferPlan>,
        /// Имена, занятые до решений: после решения план сам считает их свободными.
        taken: Vec<bool>,
        source: Store,
        dest: Store,
    },
}

struct Copy {
    id: u64,
    queue: TransferQueue,
    courier: Arc<Courier>,
    wake: Arc<Notify>,
    source: u64,
    dest: u64,
    /// Убрано из списка. Уборка временных файлов ещё может идти.
    gone: bool,
    /// Команды отправлены, а ответ не на все пришёл. После отмены это уборка временных файлов.
    busy: bool,
}

impl Desk {
    pub fn new() -> Self {
        let limits = PaneLimits {
            page_size: 2_000,
            ..PaneLimits::default()
        };
        Self {
            panes: DualPaneManager::new(limits).expect("границы панелей постоянны"),
            asked: [0; 2],
            opening: [None, None],
            trouble: [None; 2],
            carrier: VirtualCarrier::new(CarrierId(1), CarrierLimits::default())
                .expect("границы флешки постоянны"),
            plan: None,
            copies: Vec::new(),
            last: 0,
        }
    }

    /// Номера растут и между запусками: по ним названы временные файлы.
    fn number(&mut self) -> u64 {
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |d| d.as_micros() as u64);
        self.last = now.max(self.last + 1);
        self.last
    }

    /// Соединения больше нет. Списки остаются, копирование останавливается и сохраняет готовую часть.
    pub fn lose(&mut self, attempt: AttemptId) {
        self.panes.on_attempt_lost(attempt);
        for copy in &mut self.copies {
            copy.queue.on_attempt_lost(attempt);
        }
    }

    fn uses(&self, profile: u64) -> bool {
        SIDES.iter().any(|side| {
            self.panes
                .pane(*side)
                .location()
                .is_some_and(|at| at.profile.0 == profile)
        }) || self
            .copies
            .iter()
            .any(|copy| !copy.gone && (copy.source == profile || copy.dest == profile))
    }

    /// Панели, где открыта папка назначения этого копирования. Устаревший после обрыва список остаётся как есть.
    fn watching(&self, copy: usize) -> Vec<usize> {
        let (profile, _, root, dir) = self.copies[copy].queue.dest_endpoint();
        (0..2)
            .filter(|side| {
                let pane = self.panes.pane(SIDES[*side]);
                !matches!(pane.status(), DirStatus::Stale { .. })
                    && pane.location().is_some_and(|at| {
                        at.profile == profile && at.root.id == *root && at.path == *dir
                    })
            })
            .collect()
    }
}

fn project() -> ProjectId {
    ProjectId::new("files").expect("имя постоянно")
}

/// Корень и путь под ним. У сервера корень один, у Windows — буква диска.
fn split(profile: u64, path: &str) -> Result<(String, RelPath), Trouble> {
    const BAD: Trouble = "Такой путь открыть нельзя";
    let path = if profile == HERE && cfg!(windows) {
        path.replace('\\', "/")
    } else {
        path.to_string()
    };
    let (root, rest) = if profile == HERE && cfg!(windows) {
        let mut chars = path.chars();
        match (chars.next(), chars.next()) {
            (Some(letter), Some(':')) if letter.is_ascii_alphabetic() => (
                format!("{}:/", letter.to_ascii_uppercase()),
                path[2..].to_string(),
            ),
            _ => return Err(BAD),
        }
    } else if path.starts_with('/') {
        ("/".to_string(), path)
    } else {
        return Err(BAD);
    };
    let names: Vec<_> = rest.split('/').filter(|name| !name.is_empty()).collect();
    if names.is_empty() {
        return Ok((root, RelPath::root()));
    }
    RelPath::parse_relative(&names.join("/"))
        .map(|rel| (root, rel))
        .map_err(|_| BAD)
}

fn explain(fault: Fault) -> Trouble {
    match fault {
        Fault::Disconnected => NO_LINK,
        Fault::Missing => "Этой папки больше нет",
        Fault::Denied => "Нет доступа",
        Fault::NotDirectory | Fault::NotRegular => "Это не папка",
        Fault::Symlink => "Путь проходит через ссылку, запись по ней запрещена",
        Fault::NoReply => "Сервер не ответил",
        Fault::NoSpace => "Кончилось место",
        Fault::BadName => "Здесь нельзя создать файл с таким именем",
        _ => "Не удалось прочитать папку",
    }
}

fn hex(name: &RawName) -> String {
    name.as_bytes().iter().map(|b| format!("{b:02x}")).collect()
}

fn unhex(key: &str) -> Option<RawName> {
    let digits = key.as_bytes();
    if !digits.len().is_multiple_of(2) {
        return None;
    }
    let bytes = digits
        .chunks(2)
        .map(|pair| u8::from_str_radix(std::str::from_utf8(pair).ok()?, 16).ok())
        .collect::<Option<Vec<_>>>()?;
    RawName::from_bytes(bytes).ok()
}

/// «отчёт.txt» → «отчёт (2).txt».
fn numbered(name: &RawName, n: u32) -> Option<RawName> {
    let bytes = name.as_bytes();
    let dot = bytes
        .iter()
        .rposition(|b| *b == b'.')
        .filter(|at| *at > 0)
        .unwrap_or(bytes.len());
    let mut out = bytes[..dot].to_vec();
    out.extend(format!(" ({n})").bytes());
    out.extend(&bytes[dot..]);
    RawName::from_bytes(out).ok()
}

fn free_name(name: &RawName, taken: impl Fn(&RawName) -> bool) -> Option<RawName> {
    (2..1000)
        .filter_map(|n| numbered(name, n))
        .find(|new| !taken(new))
}

fn side_view(desk: &Desk, side: usize, offset: usize, limit: usize) -> Value {
    let pane = desk.panes.pane(SIDES[side]);
    let trouble = desk.trouble[side];
    let sort = pane.sort_spec();
    let field = match sort.field {
        SortField::Name => "name",
        SortField::Size => "size",
        SortField::Modified => "modified",
    };
    let descending = sort.order == SortOrder::Descending;
    if let Some((profile, address, path)) = &desk.opening[side] {
        return json!({
            "open": true, "id": place_id(*profile), "address": address, "path": path, "status": "loading", "error": "",
            "total": 0, "chosen": 0, "filter": "", "sort": field, "descending": descending, "hidden": pane.show_hidden(),
            "can_up": false, "cursor": 0, "rows": [],
        });
    }
    let Some(at) = pane.location() else {
        return json!({ "open": false, "error": trouble.unwrap_or("") });
    };
    let (status, error) = match pane.status() {
        _ if trouble.is_some() => ("error", trouble.unwrap_or("")),
        DirStatus::Unbound | DirStatus::Loading { .. } | DirStatus::Partial { .. } => {
            ("loading", "")
        }
        DirStatus::Ready => ("ready", ""),
        DirStatus::Empty => ("empty", ""),
        DirStatus::Stale { .. } => ("stale", ""),
        DirStatus::PermissionDenied { .. } => ("denied", ""),
        DirStatus::Error { kind, .. } => (
            "error",
            match kind {
                rootrunner_files::DirErrorKind::NotFound => "её больше нет",
                rootrunner_files::DirErrorKind::NotADirectory => "это не папка",
                rootrunner_files::DirErrorKind::Disconnected => "нет соединения",
                rootrunner_files::DirErrorKind::EntryLimitExceeded => "в ней слишком много файлов",
                _ => "сервер не ответил",
            },
        ),
    };
    let window = pane.window(offset, limit);
    let rows: Vec<_> = window
        .rows
        .iter()
        .map(|row| {
            let (kind, target) = match &row.kind {
                EntryKind::Directory => ("dir", ""),
                EntryKind::RegularFile => ("file", ""),
                EntryKind::Symlink { target_display } => {
                    ("link", target_display.as_deref().unwrap_or(""))
                }
                EntryKind::Unknown => ("other", ""),
            };
            let tag = row.disambiguation_tag.as_deref();
            json!({
                "key": hex(&row.raw_name),
                "name": tag.map_or(row.display_name.clone(), |tag| format!("{} [{tag}]", row.display_name)),
                "kind": kind,
                "target": target,
                "size": row.size.map_or(-1, |n| n as i64),
                "modified": row.modified_unix_secs.unwrap_or(0),
                "chosen": row.selected,
            })
        })
        .collect();
    json!({
        "open": true,
        "id": place_id(at.profile.0),
        "address": at.labels.host_label,
        "path": full_path(&at.root.label, &at.path),
        "status": status,
        "error": error,
        "total": window.total_visible,
        "chosen": pane.selected_names().len(),
        "filter": pane.filter(),
        "sort": field,
        "descending": descending,
        "hidden": pane.show_hidden(),
        "can_up": pane.can_go_up(),
        "cursor": pane.cursor_index().unwrap_or(0),
        "rows": rows,
    })
}

fn place_id(profile: u64) -> String {
    if profile == HERE {
        String::new()
    } else {
        profile.to_string()
    }
}

fn full_path(root: &str, path: &RelPath) -> String {
    format!("{root}{}", path.display_path().trim_start_matches('/'))
}

fn preview_view(state: &PreviewState) -> Value {
    match state {
        PreviewState::Idle => json!({ "state": "" }),
        PreviewState::Loading { .. } => json!({ "state": "loading" }),
        PreviewState::Error { kind, .. } => json!({ "state": "error", "error": match kind {
            PreviewErrorKind::PermissionDenied => "нет доступа",
            PreviewErrorKind::NotFound => "его больше нет",
            PreviewErrorKind::Disconnected => "нет соединения",
            PreviewErrorKind::NotRegularFile | PreviewErrorKind::SymlinkDisplayOnly => "это не обычный файл",
            _ => "ошибка чтения",
        } }),
        PreviewState::Ready(file) => match &file.content {
            PreviewContent::Empty => json!({ "state": "ready", "text": "", "cut": false }),
            PreviewContent::Text { text, .. } => {
                json!({ "state": "ready", "text": text, "cut": file.truncated })
            }
            PreviewContent::Binary { .. } => json!({ "state": "binary" }),
        },
    }
}

fn plan_view(plan: Option<&Plan>) -> Value {
    let Some(Plan { side, state, .. }) = plan else {
        return json!({ "state": "", "items": [], "ready": false, "error": "" });
    };
    match state {
        Planned::Asking => {
            json!({ "state": "asking", "side": side, "items": [], "ready": false, "error": "" })
        }
        Planned::Refused(error) => {
            json!({ "state": "refused", "side": side, "items": [], "ready": false, "error": error })
        }
        Planned::Ready { plan, taken, .. } => {
            let items: Vec<_> = plan
                .items()
                .iter()
                .zip(taken)
                .map(|(item, taken)| {
                    let choice = match () {
                        () if !taken => "",
                        () if item.is_skipped() => "skip",
                        () if item.overwrite_expected_version().is_some() => "replace",
                        () if item.is_resolved() => "rename",
                        () => "",
                    };
                    json!({
                        "name": item.source_name.display_text(),
                        "size": item.size,
                        "taken": taken,
                        "choice": choice,
                        "new_name": item.target_name.display_text(),
                    })
                })
                .collect();
            let (need, free, short) = match plan.space_status() {
                SpaceStatus::Sufficient {
                    required_bytes,
                    free_bytes,
                } => (required_bytes as i64, free_bytes as i64, false),
                SpaceStatus::Insufficient {
                    required_bytes,
                    free_bytes,
                    ..
                } => (required_bytes as i64, free_bytes as i64, true),
                SpaceStatus::UnknownFreeSpace { required_bytes } => {
                    (required_bytes as i64, -1, false)
                }
                SpaceStatus::SizeOverflow => (-1, -1, true),
            };
            json!({
                "state": "ready", "side": side, "items": items, "need": need, "free": free, "short": short,
                "ready": plan.is_ready_to_start() && plan.active_item_count() > 0, "error": "",
            })
        }
    }
}

/// Состояние файла и пояснение, если он требует решения.
fn job_state(status: &JobStatus) -> (&'static str, Trouble) {
    match status {
        JobStatus::Queued => ("waiting", ""),
        JobStatus::PreparingTemp | JobStatus::Transferring => ("moving", ""),
        JobStatus::Verifying
        | JobStatus::Committing
        | JobStatus::Reconciling
        | JobStatus::CheckingResume => ("checking", ""),
        JobStatus::Confirmed => ("done", ""),
        JobStatus::Skipped => ("skipped", ""),
        JobStatus::Paused => ("paused", "копирование остановлено"),
        JobStatus::Cancelled => ("cancelled", ""),
        JobStatus::Interrupted { reason, .. } => (
            "broken",
            match reason {
                InterruptReason::SourceDisconnected | InterruptReason::DestinationDisconnected => {
                    "связь оборвалась, готовая часть сохранена"
                }
                InterruptReason::SourceModified => "исходный файл изменился во время копирования",
                InterruptReason::PartialFileChanged => {
                    "недописанная копия изменилась, её нужно начать заново"
                }
                InterruptReason::DestinationChanged => {
                    "в папке назначения появился или изменился файл с этим именем"
                }
                InterruptReason::ResumeUnsupported => {
                    "продолжить с середины нельзя, файл начнётся заново"
                }
                InterruptReason::OutOfSpace => "кончилось место",
                InterruptReason::PermissionDenied => "нет прав на чтение или запись",
                InterruptReason::IoError => "ошибка чтения или записи",
            },
        ),
        JobStatus::Uncertain { reason, .. } => (
            "unsure",
            match reason {
                UncertainReason::CommitConfirmationLost => {
                    "ответ сервера не пришёл, неизвестно, записан ли файл"
                }
                UncertainReason::TempIntactAwaitingCommitDecision => {
                    "проверено: на место файл ещё не встал, копия цела"
                }
            },
        ),
        JobStatus::Failed { reason } => (
            "failed",
            match reason {
                TransferFailureReason::IntegrityMismatch => {
                    "контрольные суммы не совпали, файл не записан"
                }
                TransferFailureReason::DestinationDrifted => {
                    "файл назначения изменился, ничего не заменено"
                }
                TransferFailureReason::PermissionDenied => "нет прав на чтение или запись",
                TransferFailureReason::SourceMissing => "исходного файла больше нет",
                TransferFailureReason::NotRegularFile => "это не обычный файл",
                TransferFailureReason::IoError => "ошибка чтения или записи",
            },
        ),
    }
}

fn copy_view(copy: &Copy) -> Value {
    let sum = copy.queue.summary();
    let mut stuck = 0;
    let mut failed = 0;
    let mut files = Vec::new();
    for job in copy.queue.jobs() {
        let (state, note) = job_state(&job.status);
        match state {
            "paused" | "broken" | "unsure" => stuck += 1,
            "failed" => failed += 1,
            _ => continue,
        }
        if files.len() < SHOWN {
            files.push(
                json!({ "name": job.source_name.display_text(), "state": state, "note": note }),
            );
        }
    }
    json!({
        "id": copy.id as i64,
        "from": copy.queue.source_labels().host_label,
        "to": copy.queue.dest_labels().host_label,
        "done": sum.transferred_bytes,
        "total": sum.total_bytes,
        "count": sum.total_jobs - sum.skipped,
        "ready": sum.confirmed,
        "cancelled": sum.cancelled,
        "active": sum.queued + sum.transferring + sum.verifying > 0 && stuck == 0
            || sum.transferring + sum.verifying > 0,
        "busy": copy.busy,
        "stuck": stuck,
        "failed": failed,
        "files": files,
    })
}

/// Продолжает один файл тем способом, который для него безопасен. Сомнительный исход сначала проверяется.
fn go_on(queue: &mut TransferQueue, job: &TransferJobKey) {
    let has = |action| job.actions.contains(&action);
    let done = if job.paused || has(PostInterruptAction::VerifyAndResume) {
        queue.request_resume(job.id)
    } else if has(PostInterruptAction::ReconcileDestination) {
        queue.request_reconcile(job.id)
    } else if has(PostInterruptAction::ConfirmRetryCommit) {
        queue.confirm_retry_commit(job.id)
    } else if has(PostInterruptAction::ResolveDestinationConflict) {
        // Чужой файл с этим именем не заменяется, копия получает соседнее имя.
        match &job.next_name {
            Some(name) => queue
                .resolve_interrupted_destination(
                    job.id,
                    InterruptedDestChoice::Rename(name.clone()),
                )
                .and_then(|()| queue.request_resume(job.id)),
            None => Ok(()),
        }
    } else if has(PostInterruptAction::RestartWithUpdatedSource) {
        queue.restart_job_from_scratch(job.id, true)
    } else if has(PostInterruptAction::RestartFromScratch) {
        queue.restart_job_from_scratch(job.id, false)
    } else {
        Ok(())
    };
    // Отказ оставляет файл в прежнем состоянии, его причина уже на экране.
    let _ = done;
}

struct TransferJobKey {
    id: rootrunner_files::JobId,
    paused: bool,
    actions: Vec<PostInterruptAction>,
    next_name: Option<RawName>,
}

impl TransferJobKey {
    fn of(job: &TransferJob) -> Option<Self> {
        let actions = match &job.status {
            JobStatus::Paused => Vec::new(),
            JobStatus::Interrupted {
                available_actions, ..
            }
            | JobStatus::Uncertain {
                available_actions, ..
            } => available_actions.clone(),
            _ => return None,
        };
        let used =
            (2..1000).find(|n| numbered(&job.source_name, *n).as_ref() == Some(&job.target_name));
        Some(Self {
            id: job.id,
            paused: job.status == JobStatus::Paused,
            actions,
            next_name: numbered(&job.source_name, used.map_or(2, |n| n + 1)),
        })
    }
}

impl Shared {
    /// Файлы сервера или этого компьютера. Канал SFTP открывается при первой просьбе и живёт вместе с соединением.
    async fn store(&self, profile: u64) -> Result<Store, Trouble> {
        if profile == HERE {
            return Ok(self
                .local
                .get_or_init(|| async { Store::local(AttemptId::new(ProfileId(HERE), 1)) })
                .await
                .clone());
        }
        let (remote, attempt, files) = {
            let slots = held(&self.slots);
            let open = slots
                .get(&profile)
                .and_then(|slot| slot.open.as_ref())
                .ok_or(NO_LINK)?;
            (open.remote.clone(), open.attempt, open.files.clone())
        };
        let (store, _) = files
            .get_or_try_init(|| async {
                let sftp = remote.read().await.files(attempt).await.map_err(|_| {
                    "Сервер не дал открыть файлы: на нём выключен SFTP или открыто слишком много сеансов"
                })?;
                let home = sftp.home().await.unwrap_or_else(|_| "/".into());
                Ok::<_, Trouble>((Store::remote(sftp), home))
            })
            .await?;
        Ok(store.clone())
    }

    fn home(&self, profile: u64) -> String {
        if profile == HERE {
            return std::env::home_dir()
                .map(|path| path.to_string_lossy().into_owned())
                .unwrap_or_else(|| "C:/".into());
        }
        held(&self.slots)
            .get(&profile)
            .and_then(|slot| slot.open.as_ref()?.files.get())
            .map_or_else(|| "/".into(), |(_, home)| home.clone())
    }

    fn address(&self, profile: u64) -> String {
        if profile == HERE {
            return "Этот компьютер".into();
        }
        held(&self.store)
            .as_ref()
            .and_then(|store| store.find(profile))
            .map(|server| server.node.label())
            .unwrap_or_default()
    }

    async fn show(self: Arc<Self>, side: usize, number: u64, profile: u64, path: String) {
        let opened = async {
            let store = self.store(profile).await?;
            let path = if path.is_empty() {
                self.home(profile)
            } else {
                path
            };
            let (root, rel) = split(profile, &path)?;
            let id = RootId::new(root.clone()).map_err(|_| "Такой путь открыть нельзя")?;
            store.add_root(id.clone(), &root).await.map_err(explain)?;
            Ok::<_, Trouble>((store, root, id, rel))
        }
        .await;
        let first = {
            let mut desk = held(&self.desk);
            if desk.asked[side] != number {
                return;
            }
            desk.opening[side] = None;
            match opened {
                Err(error) => {
                    desk.trouble[side] = Some(error);
                    None
                }
                Ok((store, root, id, rel)) => {
                    desk.trouble[side] = None;
                    let labels = EndpointLabels::new(self.address(profile), "", "", root.clone());
                    let request = desk.panes.open_root(
                        SIDES[side],
                        store.attempt(),
                        ProjectRoot::new(id, project(), root, false),
                        labels,
                        rel,
                    );
                    Some((store, request))
                }
            }
        };
        self.tell(side);
        if let Some((store, request)) = first {
            self.load(side, store, request).await;
        }
    }

    /// Читает папку страницами. Уход из папки прекращает чтение: её ответы панель больше не принимает.
    async fn load(self: Arc<Self>, side: usize, store: Store, first: PageRequest) {
        let mut request = Some(first);
        while let Some(ask) = request {
            let answer = store.page(&ask).await;
            request = {
                let mut desk = held(&self.desk);
                match desk.panes.apply_page(SIDES[side], answer) {
                    ApplyPageOutcome::Applied => {
                        desk.panes.request_next_page(SIDES[side]).ok().flatten()
                    }
                    _ => None,
                }
            };
            self.tell(side);
        }
    }

    async fn follow(self: Arc<Self>, side: usize, request: PageRequest) {
        match self.store(request.attempt.profile().0).await {
            Ok(store) => self.load(side, store, request).await,
            Err(error) => {
                held(&self.desk).trouble[side] = Some(error);
                self.tell(side);
            }
        }
    }

    /// Соединение открыто снова: панели перечитывают папку, остановленное копирование можно продолжить.
    pub(crate) async fn restore(self: Arc<Self>, profile: u64) {
        if !held(&self.desk).uses(profile) {
            return;
        }
        let Ok(store) = self.store(profile).await else {
            return;
        };
        let roots: HashSet<RootId> = {
            let desk = held(&self.desk);
            let panes = SIDES
                .iter()
                .filter_map(|side| desk.panes.pane(*side).location());
            let panes = panes
                .filter(|at| at.profile.0 == profile)
                .map(|at| at.root.id.clone());
            let copies = desk.copies.iter().flat_map(|copy| {
                let source = copy.queue.source_endpoint();
                let dest = copy.queue.dest_endpoint();
                [(source.0, source.2.clone()), (dest.0, dest.2.clone())]
            });
            let copies = copies
                .filter(|(at, _)| at.0 == profile)
                .map(|(_, root)| root);
            panes.chain(copies).collect()
        };
        for root in roots {
            let path = root.as_str().to_string();
            let _ = store.add_root(root, &path).await;
        }
        let requests: Vec<_> = {
            let mut desk = held(&self.desk);
            for copy in &mut desk.copies {
                if copy.source == profile
                    && copy.queue.rebind_source_attempt(store.attempt()).is_ok()
                {
                    copy.courier.rebind_source(store.clone());
                }
                if copy.dest == profile && copy.queue.rebind_dest_attempt(store.attempt()).is_ok() {
                    copy.courier.rebind_dest(store.clone());
                }
            }
            (0..2)
                .filter_map(|side| {
                    let request = desk
                        .panes
                        .rebind_attempt(SIDES[side], store.attempt())
                        .ok()??;
                    desk.trouble[side] = None;
                    Some((side, request))
                })
                .collect()
        };
        self.tell(COPYING);
        for (side, request) in requests {
            tokio::spawn(self.clone().load(side, store.clone(), request));
        }
    }

    async fn look(self: Arc<Self>, side: usize, request: rootrunner_files::PreviewRequest) {
        if let Ok(store) = self.store(request.attempt.profile().0).await {
            let answer = store.preview(&request).await;
            held(&self.desk).panes.apply_preview(SIDES[side], answer);
            self.tell(side);
        }
    }

    async fn plan(self: Arc<Self>, side: usize, number: u64) {
        let state = match self.prepare(side).await {
            Ok(state) => state,
            Err(error) => Planned::Refused(error),
        };
        {
            let mut desk = held(&self.desk);
            match &mut desk.plan {
                Some(plan) if plan.number == number => plan.state = state,
                _ => return,
            }
        }
        self.tell(COPYING);
    }

    async fn prepare(&self, side: usize) -> Result<Planned, Trouble> {
        let (from, at, names) = {
            let desk = held(&self.desk);
            let from = desk.carrier.source().cloned().ok_or("Флешка пуста")?;
            let at = desk
                .panes
                .pane(SIDES[side])
                .location()
                .cloned()
                .ok_or("В этой панели не открыта папка")?;
            let names: Vec<_> = desk
                .carrier
                .items()
                .iter()
                .map(|item| item.name.clone())
                .collect();
            (from, at, names)
        };
        let source = self
            .store(from.profile.0)
            .await
            .map_err(|_| "Нет соединения с тем местом, откуда взяты файлы")?;
        let dest = self.store(at.profile.0).await?;
        source
            .add_root(from.root.clone(), from.root.as_str())
            .await
            .map_err(explain)?;
        let place = dest
            .destination(
                at.root.project.clone(),
                at.root.id.clone(),
                at.path.clone(),
                at.labels.clone(),
                &names,
            )
            .await
            .map_err(explain)?;
        let mut desk = held(&self.desk);
        // После повторного входа сведения на флешке остаются в силе: версия каждого файла сверяется перед записью.
        if from.attempt != source.attempt() {
            let items = desk.carrier.items().to_vec();
            let renewed = CarrierSource {
                attempt: source.attempt(),
                ..from
            };
            desk.carrier
                .load_explicit(renewed, items)
                .map_err(|_| "Флешка пуста")?;
        }
        let mut plan = TransferPlan::build(&desk.carrier, place).map_err(|_| "Флешка пуста")?;
        // Неизвестное свободное место видно в плане, запуск с ним — решение пользователя.
        plan.set_allow_unknown_free_space(true);
        let taken = plan
            .items()
            .iter()
            .map(|item| item.conflict != PlanConflict::None)
            .collect();
        Ok(Planned::Ready {
            plan: Box::new(plan),
            taken,
            source,
            dest,
        })
    }
}

/// Выполняет команды одного копирования, пока оно есть в списке.
async fn drive(shared: Weak<Shared>, id: u64, courier: Arc<Courier>, wake: Arc<Notify>) {
    let mut running = FuturesUnordered::new();
    let mut busy = true;
    loop {
        let refresh = {
            let Some(shared) = shared.upgrade() else {
                return;
            };
            let mut desk = held(&shared.desk);
            let Some(at) = desk.copies.iter().position(|copy| copy.id == id) else {
                return;
            };
            let copy = &mut desk.copies[at];
            running.extend(
                copy.queue
                    .drain_commands()
                    .into_iter()
                    .map(|command| courier.run(command)),
            );
            copy.busy = !running.is_empty();
            if copy.gone && !copy.busy {
                desk.copies.remove(at);
                return;
            }
            let was = busy;
            busy = copy.queue.active_count() > 0;
            let mut requests = Vec::new();
            if was && !busy {
                for side in desk.watching(at) {
                    if let Ok(request) = desk.panes.refresh(SIDES[side]) {
                        requests.push((side, request));
                    }
                }
            }
            requests
        };
        for (side, request) in refresh {
            if let Some(shared) = shared.upgrade() {
                tokio::spawn(shared.follow(side, request));
            }
        }
        tokio::select! {
            Some(event) = running.next(), if !running.is_empty() => {
                let Some(shared) = shared.upgrade() else { return };
                if let Some(copy) = held(&shared.desk).copies.iter_mut().find(|copy| copy.id == id) {
                    copy.queue.apply_event(event);
                }
                shared.tell(COPYING);
            }
            () = wake.notified() => {}
        }
    }
}

/// Методы для клиента. Возвращаются сразу, чтение и запись идут в потоках библиотеки.
impl Engine {
    pub fn files_open(&self, side: usize, profile: u64, path: String) {
        let address = self.shared.address(profile);
        let number = {
            let mut desk = held(&self.shared.desk);
            let number = desk.number();
            desk.asked[side] = number;
            desk.opening[side] = Some((profile, address, path.clone()));
            number
        };
        self.runtime
            .spawn(self.shared.clone().show(side, number, profile, path));
    }

    pub fn files_view(&self, side: usize, offset: usize, limit: usize) -> Value {
        side_view(&held(&self.shared.desk), side, offset, limit.min(500))
    }

    /// what: enter, up, back, refresh.
    pub fn files_go(&self, side: usize, what: &str, key: &str) -> bool {
        let request = {
            let mut desk = held(&self.shared.desk);
            if desk.opening[side].is_some() {
                return false;
            }
            desk.trouble[side] = None;
            let (panes, at) = (&mut desk.panes, SIDES[side]);
            match what {
                "enter" => unhex(key).and_then(|name| panes.enter_dir(at, &name).ok()),
                "up" => panes.go_up(at).ok().flatten(),
                "back" => match panes.go_back(at) {
                    BackOutcome::ReloadRequired { request, .. } => Some(request),
                    _ => None,
                },
                _ => panes.refresh(at).ok(),
            }
        };
        let going = request.is_some();
        if let Some(request) = request {
            self.runtime
                .spawn(self.shared.clone().follow(side, request));
        }
        going
    }

    pub fn files_cursor(&self, side: usize, index: usize) {
        held(&self.shared.desk)
            .panes
            .pane_mut(SIDES[side])
            .move_cursor(index);
    }

    pub fn files_pick(&self, side: usize, index: usize, mode: &str) {
        let mut desk = held(&self.shared.desk);
        let pane = desk.panes.pane_mut(SIDES[side]);
        let name = pane.visible_name(index).cloned();
        match (mode, name) {
            ("all", _) => {
                pane.select_all_visible();
            }
            ("one", Some(name)) => {
                let _ = pane.select_single(&name);
            }
            ("toggle", Some(name)) => {
                let _ = pane.toggle_select(&name);
            }
            ("range", Some(name)) => {
                // Без отметок отсчёт идёт от курсора.
                if pane.selected_names().is_empty()
                    && let Some(from) = pane.cursor().cloned()
                {
                    let _ = pane.select_single(&from);
                }
                let _ = pane.select_range_to(&name);
            }
            _ => pane.clear_selection(),
        }
    }

    pub fn files_filter(&self, side: usize, text: &str) {
        let mut desk = held(&self.shared.desk);
        desk.panes.pane_mut(SIDES[side]).set_filter(text);
    }

    pub fn files_set(&self, side: usize, what: &str, value: &str) {
        let mut desk = held(&self.shared.desk);
        let pane = desk.panes.pane_mut(SIDES[side]);
        let mut sort: SortSpec = pane.sort_spec();
        match what {
            "sort" => {
                sort.field = match value {
                    "size" => SortField::Size,
                    "modified" => SortField::Modified,
                    _ => SortField::Name,
                }
            }
            "descending" => {
                sort.order = if value == "true" {
                    SortOrder::Descending
                } else {
                    SortOrder::Ascending
                }
            }
            "hidden" => pane.set_show_hidden(value == "true"),
            _ => {}
        }
        pane.set_sort(sort);
    }

    pub fn files_preview(&self, side: usize, key: &str) {
        let request = {
            let mut desk = held(&self.shared.desk);
            unhex(key).and_then(|name| desk.panes.request_preview(SIDES[side], &name).ok())
        };
        if let Some(request) = request {
            self.runtime.spawn(self.shared.clone().look(side, request));
        }
    }

    pub fn files_text(&self, side: usize) -> Value {
        preview_view(held(&self.shared.desk).panes.pane(SIDES[side]).preview())
    }

    pub fn carrier_take(&self, side: usize) -> Value {
        let skipped = {
            let mut desk = held(&self.shared.desk);
            let desk = &mut *desk;
            let pane = desk.panes.pane(SIDES[side]);
            let asked = pane.selected_names().len();
            match desk.carrier.load_from_pane(pane) {
                Ok(report) => asked - report.loaded_files,
                Err(_) => {
                    return json!({ "count": 0, "skipped": asked, "bytes": 0, "address": "" });
                }
            }
        };
        let mut out = self.carrier();
        out["skipped"] = json!(skipped);
        out
    }

    pub fn carrier(&self) -> Value {
        let desk = held(&self.shared.desk);
        json!({
            "count": desk.carrier.len(),
            "bytes": desk.carrier.total_bytes_checked().unwrap_or(0),
            "address": desk.carrier.source().map_or("", |from| &from.labels.host_label),
            "skipped": 0,
        })
    }

    pub fn carrier_clear(&self) {
        held(&self.shared.desk).carrier.clear();
    }

    pub fn plan(&self, side: usize) {
        let number = {
            let mut desk = held(&self.shared.desk);
            let number = desk.number();
            desk.plan = Some(Plan {
                side,
                number,
                state: Planned::Asking,
            });
            number
        };
        self.runtime.spawn(self.shared.clone().plan(side, number));
    }

    pub fn plan_state(&self) -> Value {
        plan_view(held(&self.shared.desk).plan.as_ref())
    }

    pub fn plan_choose(&self, index: usize, choice: &str) -> bool {
        let mut desk = held(&self.shared.desk);
        let Some(Plan {
            state: Planned::Ready { plan, .. },
            ..
        }) = &mut desk.plan
        else {
            return false;
        };
        let Some(name) = plan.items().get(index).map(|item| item.source_name.clone()) else {
            return false;
        };
        // Прежнее решение снимается: план снова видит, чем занято исходное имя.
        let _ = plan.resolve_rename(index, name.clone());
        match choice {
            "skip" => plan.resolve_skip(index).is_ok(),
            "rename" => {
                let new = free_name(&name, |new| {
                    plan.dest().existing.contains_key(new)
                        || plan.items().iter().any(|item| {
                            item.index != index && !item.is_skipped() && item.target_name == *new
                        })
                });
                new.is_some_and(|new| plan.resolve_rename(index, new).is_ok())
            }
            "replace" => {
                let version = match &plan.items()[index].conflict {
                    PlanConflict::ExistsOnDestination {
                        existing_version: Some(version),
                    } => version.clone(),
                    _ => return false,
                };
                plan.resolve_overwrite(index, version).is_ok()
            }
            _ => false,
        }
    }

    pub fn plan_drop(&self) {
        held(&self.shared.desk).plan = None;
    }

    pub fn plan_start(&self) -> bool {
        let mut desk = held(&self.shared.desk);
        let id = desk.number();
        let Some(Plan {
            state: Planned::Ready {
                plan, source, dest, ..
            },
            ..
        }) = &desk.plan
        else {
            return false;
        };
        let limits = TransferLimits {
            chunk_size_bytes: 256 * 1024,
            ..TransferLimits::default()
        };
        let Ok(mut queue) =
            TransferQueue::from_plan(TransferId(id), desk.carrier.id(), plan, limits)
        else {
            return false;
        };
        queue.start();
        let courier = Arc::new(Courier::new(source.clone(), dest.clone()));
        let wake = Arc::new(Notify::new());
        let copy = Copy {
            id,
            queue,
            courier: courier.clone(),
            wake: wake.clone(),
            source: source.attempt().profile().0,
            dest: dest.attempt().profile().0,
            gone: false,
            busy: true,
        };
        desk.copies.push(copy);
        desk.plan = None;
        self.runtime
            .spawn(drive(Arc::downgrade(&self.shared), id, courier, wake));
        true
    }

    pub fn transfers(&self) -> Value {
        let desk = held(&self.shared.desk);
        desk.copies
            .iter()
            .filter(|copy| !copy.gone)
            .map(copy_view)
            .collect()
    }

    /// action: go, pause, cancel, drop. Убрать из списка можно только законченное или отменённое.
    pub fn transfer_do(&self, id: u64, action: &str) {
        let mut desk = held(&self.shared.desk);
        let Some(copy) = desk.copies.iter_mut().find(|copy| copy.id == id) else {
            return;
        };
        match action {
            "go" => {
                let jobs: Vec<_> = copy
                    .queue
                    .jobs()
                    .iter()
                    .filter_map(TransferJobKey::of)
                    .collect();
                for job in &jobs {
                    go_on(&mut copy.queue, job);
                }
            }
            "pause" => copy.queue.pause_all(),
            "cancel" => copy.queue.cancel_all(),
            "drop" => copy.gone = copy.queue.jobs().iter().all(|job| job.status.is_terminal()),
            _ => {}
        }
        copy.busy = true;
        copy.wake.notify_one();
        drop(desk);
        self.shared.tell(COPYING);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_path_is_a_root_and_plain_names() {
        let (root, rel) = split(7, "/var//log/").unwrap();
        assert_eq!(
            (root.as_str(), rel.display_path().as_str()),
            ("/", "/var/log")
        );
        assert!(split(7, "/").unwrap().1.is_root());
        for bad in ["", "var/log", "/var/../etc"] {
            assert!(split(7, bad).is_err(), "{bad}");
        }
        if cfg!(windows) {
            let (root, rel) = split(HERE, r"c:\Users\me").unwrap();
            assert_eq!(full_path(&root, &rel), "C:/Users/me");
            assert!(split(HERE, r"\\server\share").is_err());
        }
    }

    #[test]
    fn a_taken_name_gets_the_next_number() {
        let name = |text: &str| RawName::from_str_checked(text).unwrap();
        let taken = [name("a (2).txt")];
        assert_eq!(
            free_name(&name("a.txt"), |new| taken.contains(new)),
            Some(name("a (3).txt"))
        );
        assert_eq!(numbered(&name(".env"), 2), Some(name(".env (2)")));
        assert_eq!(unhex(&hex(&name("ёж"))), Some(name("ёж")));
        assert_eq!(unhex("zz"), None);
    }
}
