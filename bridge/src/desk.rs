//! Файловый менеджер клиента: две панели, флешка, план и копирование. Правила живут в rootrunner-files,
//! чтение и запись — в rootrunner-core. Здесь их связывают с соединениями и готовят ответы для клиента.

use std::{
    collections::{BTreeSet, HashSet},
    sync::{
        Arc, Weak,
        atomic::{AtomicBool, Ordering},
    },
    time::{SystemTime, UNIX_EPOCH},
};

use futures_util::stream::{FuturesUnordered, StreamExt};
use rootrunner_core::files::{Courier, EntryInfo, Fault, Store};
use rootrunner_files::{
    ApplyPageOutcome, AttemptId, BackOutcome, CarrierId, CarrierLimits, CarrierSource,
    ConflictResolution, DeedHiddenBy, DeedKind, DeedState, DirStatus, DualPaneManager,
    EndpointLabels, EntryKind, FileVersion, FilesError, InterruptReason, InterruptedDestChoice,
    JobStatus, MAX_DEED_DELETE_BATCH, NamePlatform, OpenDirId, PageRequest, PaneLimits, PaneSide,
    PlanConflict, PostInterruptAction, PreviewContent, PreviewErrorKind, PreviewPayload,
    PreviewResponse, PreviewState, ProfileId, ProjectId, ProjectRoot, RawName, RelPath, RootId,
    SortField, SortOrder, SortSpec, SpaceStatus, StaleDecisionReason, TransferFailureReason,
    TransferId, TransferJob, TransferLimits, TransferPlan, TransferQueue, UncertainReason,
    VirtualCarrier, entry_hidden_by, mark_visually_ambiguous, validate_new_name,
    validate_raw_name_on_platform,
};
use serde_json::{Value, json};
use tokio::sync::Notify;

use crate::engine::{Engine, Shared, held};

/// Номер этого компьютера. У сохранённых серверов номера начинаются с единицы.
pub const HERE: u64 = 0;
/// Событие про копирование, а не про панель.
pub const COPYING: usize = 2;
const SIDES: [PaneSide; 2] = [PaneSide::Left, PaneSide::Right];
/// Столько файлов с вопросами показывает одно копирование или действие с файлами.
const SHOWN: usize = 50;
const NO_LINK: &str = "Нет соединения с этим сервером";
const LOCAL_HOST: &str = "Этот компьютер";
const LOCAL_USER: &str = "локально";

type Trouble = &'static str;

#[derive(Clone)]
struct EndpointInfo {
    address: String,
    user: String,
    host: String,
}

#[derive(Clone)]
struct EndpointView {
    address: String,
    user: String,
    host: String,
    path: String,
}

impl EndpointView {
    fn to_json(&self) -> Value {
        json!({
            "address": self.address,
            "user": self.user,
            "host": self.host,
            "path": self.path,
        })
    }
}

pub struct Desk {
    panes: DualPaneManager,
    /// Номер последней просьбы открыть место. Опоздавший ответ прежней просьбы не нужен.
    asked: [u64; 2],
    /// Куда панель переходит прямо сейчас: машина, её подпись и путь.
    opening: [Option<(u64, EndpointInfo, String)>; 2],
    trouble: [Option<Trouble>; 2],
    preview_error: [Option<Trouble>; 2],
    deeds: [Option<Deed>; 2],
    carrier: VirtualCarrier,
    carrier_gen: u64,
    plan: Option<Plan>,
    copies: Vec<Copy>,
    last: u64,
    #[cfg(test)]
    recheck_gate: Option<(Arc<Notify>, Arc<Notify>)>,
}

struct Plan {
    side: usize,
    number: u64,
    carrier_gen: u64,
    from: Option<EndpointView>,
    to: Option<EndpointView>,
    state: Planned,
}

enum Planned {
    Asking,
    Refused(Trouble),
    Ready {
        plan: Box<TransferPlan>,
        /// Имена, занятые до решений или ставшие спорными при перепроверке.
        taken: Vec<bool>,
        /// Номер последнего files_open в панели назначения на момент построения плана.
        dest_asked: u64,
        /// Пояснение, если проверка перед запуском вернула пользователя к выбору.
        notice: Option<String>,
        source: Store,
        dest: Store,
    },
    Checking {
        check_number: u64,
        plan: Box<TransferPlan>,
        taken: Vec<bool>,
        dest_asked: u64,
        source: Store,
        dest: Store,
    },
    Started(u64),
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

#[derive(Clone)]
struct DeedDetail {
    name: String,
    full_name: String,
    kind: &'static str,
    ok: bool,
    note: String,
    tag: String,
    ambiguous: bool,
}

#[derive(Clone)]
struct DeleteTarget {
    name: RawName,
    display_name: String,
    full_name: String,
    kind: EntryKind,
    version: Option<FileVersion>,
    tag: String,
    ambiguous: bool,
}

#[derive(Clone)]
enum VerifyPending {
    Mkdir {
        name: RawName,
    },
    Touch {
        name: RawName,
    },
    Rename {
        from: RawName,
        to: RawName,
        from_kind: EntryKind,
        from_version: Option<FileVersion>,
    },
    Remove {
        done_count: usize,
        failed_details: Vec<DeedDetail>,
        failed_total: usize,
        uncertain: DeleteTarget,
        unsent_count: usize,
    },
}

struct Deed {
    id: u64,
    what: DeedKind,
    state: DeedState,
    profile: u64,
    attempt: AttemptId,
    open_dir_id: OpenDirId,
    asked_seq: u64,
    root: RootId,
    dir: RelPath,
    host: String,
    user: String,
    is_root: bool,
    path: String,
    place: String,
    name: String,
    from_name: String,
    target_raw: Option<RawName>,
    names: Vec<String>,
    count: usize,
    done: usize,
    failed: usize,
    files: usize,
    dirs: usize,
    links: usize,
    other: usize,
    hidden_by: DeedHiddenBy,
    base_done_note: String,
    note: String,
    details: Vec<DeedDetail>,
    pending_delete: Option<Vec<DeleteTarget>>,
    cancel_batch: Option<Arc<AtomicBool>>,
    verify: Option<VerifyPending>,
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
            preview_error: [None; 2],
            deeds: [None, None],
            carrier: VirtualCarrier::new(CarrierId(1), CarrierLimits::default())
                .expect("границы флешки постоянны"),
            carrier_gen: 0,
            plan: None,
            copies: Vec::new(),
            last: 0,
            #[cfg(test)]
            recheck_gate: None,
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

    /// Соединения больше нет. Списки остаются, план с этим соединением отклоняется,
    /// копирование останавливается и сохраняет готовую часть.
    pub fn lose(&mut self, attempt: AttemptId) {
        self.panes.on_attempt_lost(attempt);
        for (side, pane_side) in SIDES.iter().enumerate() {
            if self
                .panes
                .pane(*pane_side)
                .location()
                .is_some_and(|at| at.attempt == attempt)
            {
                self.preview_error[side] = None;
            }
        }
        if let Some(plan) = &mut self.plan {
            let affected = match &plan.state {
                Planned::Ready { plan, .. } | Planned::Checking { plan, .. } => {
                    plan.source().attempt == attempt || plan.dest().attempt == attempt
                }
                _ => false,
            };
            if affected {
                plan.state = Planned::Refused(
                    "Связь с сервером прервалась — закройте план и повторите после переподключения",
                );
            }
        }
        for copy in &mut self.copies {
            copy.queue.on_attempt_lost(attempt);
        }
        for deed in self.deeds.iter_mut().flatten() {
            if deed.attempt != attempt {
                continue;
            }
            match deed.state {
                DeedState::Asking => {
                    deed.pending_delete = None;
                    deed.state = DeedState::Failed;
                    deed.note = "Связь с сервером прервалась — удаление отменено".into();
                }
                DeedState::Working => {
                    deed.state = DeedState::Unknown;
                    deed.cancel_batch = None;
                    deed.note = "Связь оборвалась во время действия — итог неизвестен, повтор не запускался. После возврата связи проверим на диске.".into();
                }
                _ => {}
            }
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
                self.opening[*side].is_none() && {
                    let pane = self.panes.pane(SIDES[*side]);
                    !matches!(pane.status(), DirStatus::Stale { .. })
                        && pane.location().is_some_and(|at| {
                            at.profile == profile && at.root.id == *root && at.path == *dir
                        })
                }
            })
            .collect()
    }

    /// Проверяет, что панель назначения всё ещё открыта на том же профиле, попытке и каталоге.
    fn verify_dest_pane_matches(
        &self,
        side: usize,
        dest_attempt: AttemptId,
        dest_root: &RootId,
        dest_dir: &RelPath,
        expected_asked: u64,
    ) -> Result<(), Trouble> {
        if self.opening[side].is_some() || self.asked[side] != expected_asked {
            return Err("В панели назначения выбрано другое место — откройте план заново");
        }
        if self.trouble[side].is_some() {
            return Err("Панель назначения в состоянии ошибки — откройте план заново");
        }
        let pane = self.panes.pane(SIDES[side]);
        if matches!(pane.status(), DirStatus::Stale { .. }) {
            return Err("Связь с назначением прервалась — переподключитесь и откройте план заново");
        }
        let Some(loc) = pane.location() else {
            return Err("В панели назначения больше не открыта папка — откройте план заново");
        };
        if loc.profile != dest_attempt.profile() {
            return Err(
                "В панели назначения выбран другой сервер или компьютер — откройте план заново",
            );
        }
        if loc.attempt != dest_attempt {
            return Err("Соединение с назначением обновилось — откройте план заново");
        }
        if loc.root.id != *dest_root || loc.path != *dest_dir {
            return Err("В панели назначения открыта другая папка — откройте план заново");
        }
        Ok(())
    }

    fn dest_pane_has(&self, side: usize, plan: &TransferPlan, cand: &RawName) -> bool {
        if self.opening[side].is_some() {
            return false;
        }
        let pane = self.panes.pane(SIDES[side]);
        pane.location().is_some_and(|loc| {
            loc.profile == plan.dest().profile
                && loc.attempt == plan.dest().attempt
                && loc.root.id == plan.dest().root
                && loc.path == plan.dest().dir
        }) && pane.entry_by_name(cand).is_some()
    }

    fn copy_conflict(
        &self,
        profile: u64,
        root: &RootId,
        dir: &RelPath,
        name: &RawName,
        is_create: bool,
    ) -> Option<&'static str> {
        let target = dir.join(name.clone()).ok()?;
        if let Some(Plan {
            state: Planned::Checking { plan, .. },
            ..
        }) = &self.plan
        {
            if !is_create && plan.source().profile.0 == profile && &plan.source().root == root {
                for item in plan.items() {
                    if !item.is_skipped() && path_overlaps(&target, &item.source_path) {
                        return Some("Сейчас проверяется план копирования этого файла — подождите");
                    }
                }
            }
            if plan.dest().profile.0 == profile
                && &plan.dest().root == root
                && (path_overlaps(&target, &plan.dest().dir)
                    || plan.items().iter().any(|item| {
                        !item.is_skipped()
                            && plan
                                .dest()
                                .dir
                                .join(item.target_name.clone())
                                .is_ok_and(|p| path_overlaps(&target, &p))
                    }))
            {
                return Some("Сейчас проверяется план копирования в эту папку — подождите");
            }
        }
        for copy in &self.copies {
            let (src_profile, _, src_root) = copy.queue.source_endpoint();
            let (dst_profile, _, dst_root, _) = copy.queue.dest_endpoint();
            for job in copy.queue.jobs() {
                let active_job = !job.status.is_terminal() || copy.busy;
                if !active_job {
                    continue;
                }
                if !is_create
                    && src_profile.0 == profile
                    && src_root == root
                    && path_overlaps(&target, &job.source_path)
                {
                    return Some(if target == job.source_path {
                        "Этот файл сейчас копируется — дождитесь завершения или отмените копирование"
                    } else {
                        "Внутри этой папки сейчас идёт копирование — изменить её пока нельзя"
                    });
                }
                if dst_profile.0 == profile && dst_root == root {
                    if path_overlaps(&target, &job.temp_path) {
                        return Some(
                            "Это временный файл идущего копирования — остановите копирование (F9) вместо удаления или переименования",
                        );
                    }
                    if path_overlaps(&target, &job.final_path) {
                        return Some(if target == job.final_path {
                            "В этот файл сейчас идёт копирование — дождитесь завершения или отмените копирование"
                        } else {
                            "Внутри этой папки сейчас идёт копирование — изменить её пока нельзя"
                        });
                    }
                }
            }
        }
        None
    }

    /// Пока действие идёт, из папки не уходим: итог по каждому имени должен дойти до пользователя.
    fn working(&self, side: usize) -> bool {
        self.deeds[side]
            .as_ref()
            .is_some_and(|d| d.state == DeedState::Working)
    }

    fn deed_matches(
        &self,
        side: usize,
        deed_id: u64,
        attempt: AttemptId,
        root: &RootId,
        dir: &RelPath,
    ) -> bool {
        self.opening[side].is_none()
            && self.deeds[side]
                .as_ref()
                .is_some_and(|d| d.id == deed_id && d.attempt == attempt)
            && self.panes.pane(SIDES[side]).location().is_some_and(|loc| {
                loc.attempt == attempt && loc.root.id == *root && loc.path == *dir
            })
    }

    fn refresh_same_dir_peer(
        &mut self,
        side: usize,
        profile: u64,
        attempt: AttemptId,
        root: &RootId,
        dir: &RelPath,
    ) -> Option<(usize, PageRequest)> {
        let other = 1 - side;
        if self.opening[other].is_some() {
            return None;
        }
        let pane = self.panes.pane(SIDES[other]);
        if matches!(pane.status(), DirStatus::Stale { .. }) {
            return None;
        }
        let matches = pane.location().is_some_and(|loc| {
            loc.profile.0 == profile
                && loc.attempt == attempt
                && loc.root.id == *root
                && loc.path == *dir
        });
        if !matches {
            return None;
        }
        self.panes.pane_mut(SIDES[other]).invalidate_current_cache();
        self.panes
            .refresh(SIDES[other])
            .ok()
            .map(|req| (other, req))
    }

    fn update_deed_visibility(&mut self, side: usize) {
        let pane = self.panes.pane(SIDES[side]);
        let show_hidden = pane.show_hidden();
        let filter = pane.filter().to_owned();
        let Some(deed) = self.deeds[side].as_mut() else {
            return;
        };
        if deed.state != DeedState::Done {
            return;
        }
        let Some(target) = deed.target_raw.as_ref() else {
            return;
        };
        let hidden_by = entry_hidden_by(target, show_hidden, &filter);
        deed.hidden_by = hidden_by;
        deed.note = with_hidden_suffix(&deed.base_done_note, hidden_by, &filter);
    }
}

fn path_overlaps(target: &RelPath, active: &RelPath) -> bool {
    let t = target.segments();
    let a = active.segments();
    t == a || (!t.is_empty() && a.starts_with(t))
}

fn name_platform(profile: u64) -> NamePlatform {
    if profile == HERE && cfg!(windows) {
        NamePlatform::Windows
    } else {
        NamePlatform::Posix
    }
}

fn kind_label(kind: &EntryKind) -> &'static str {
    match kind {
        EntryKind::Directory => "dir",
        EntryKind::RegularFile => "file",
        EntryKind::Symlink { .. } => "link",
        EntryKind::Unknown => "other",
    }
}

fn with_hidden_suffix(base: &str, hidden_by: DeedHiddenBy, filter: &str) -> String {
    match hidden_by {
        DeedHiddenBy::None => base.to_owned(),
        DeedHiddenBy::Hidden => {
            format!("{base} — скрыто (нажмите Ctrl+., чтобы показать скрытые)")
        }
        DeedHiddenBy::Filter => {
            format!("{base} — скрыто текущим фильтром «{filter}»")
        }
        DeedHiddenBy::Both => {
            format!("{base} — скрыто (скрытые выключены и активен фильтр «{filter}»)")
        }
    }
}

fn explain_deed(what: DeedKind, fault: Fault) -> &'static str {
    match fault {
        Fault::Disconnected => NO_LINK,
        Fault::NoReply => "Сервер не ответил — итог неизвестен",
        Fault::Exists => "Запись с таким именем уже существует",
        Fault::Missing => match what {
            DeedKind::Remove => "Объект уже исчез до удаления",
            DeedKind::Rename => "Исходный файл или папка уже исчезли",
            _ => "Этой папки больше нет",
        },
        Fault::Denied => "Нет прав на это действие",
        Fault::ReadOnly => "Файл доступен только для чтения",
        Fault::Busy => "Файл открыт другой программой",
        Fault::NotEmpty => {
            "Папка не пуста — удалите её содержимое или выполните удаление в терминале"
        }
        Fault::Changed => "Объект изменился после вопроса — ничего не удалено",
        Fault::Symlink => "Путь проходит через символическую ссылку — действие запрещено",
        Fault::NoSpace => "На диске кончилось место",
        Fault::BadName => "Недопустимое имя для этой системы",
        Fault::NotDirectory => "Это не папка",
        Fault::NotRegular => "Неподходящий тип файла",
        Fault::Unsupported => "Сервер не поддерживает это действие",
        Fault::Io => "Ошибка ввода-вывода при выполнении действия",
    }
}

fn info_matches_snapshot(
    info: &EntryInfo,
    expected_kind: &EntryKind,
    expected_version: Option<&FileVersion>,
) -> bool {
    let kind_ok = matches!(
        (&info.kind, expected_kind),
        (EntryKind::Directory, EntryKind::Directory)
            | (EntryKind::RegularFile, EntryKind::RegularFile)
            | (EntryKind::Symlink { .. }, EntryKind::Symlink { .. })
            | (EntryKind::Unknown, EntryKind::Unknown)
    );
    if !kind_ok {
        return false;
    }
    if info.kind.is_regular_file()
        && let Some(ver) = expected_version
    {
        return info.version.as_ref().is_some_and(|cur| ver.matches(cur));
    }
    true
}

fn deed_view(deed: Option<&Deed>) -> Value {
    let Some(d) = deed else {
        return json!({});
    };
    let details: Vec<Value> = d
        .details
        .iter()
        .take(SHOWN)
        .map(|it| {
            json!({
                "name": it.name,
                "full_name": it.full_name,
                "kind": it.kind,
                "ok": it.ok,
                "note": it.note,
                "tag": it.tag,
                "ambiguous": it.ambiguous,
            })
        })
        .collect();
    json!({
        "id": d.id as i64,
        "what": d.what.as_str(),
        "state": d.state.as_str(),
        "name": d.name,
        "names": d.names,
        "count": d.count as i64,
        "place": d.place,
        "user": d.user,
        "note": d.note,
        "host": d.host,
        "path": d.path,
        "is_root": d.is_root,
        "done": d.done as i64,
        "failed": d.failed as i64,
        "files": d.files as i64,
        "dirs": d.dirs as i64,
        "links": d.links as i64,
        "other": d.other as i64,
        "hidden_by": d.hidden_by.as_str(),
        "from_name": d.from_name,
        "details": details,
    })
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

fn preview_request_error(err: &FilesError) -> Trouble {
    match err {
        FilesError::SymlinkDisplayOnly => "символьные ссылки не открываются для просмотра",
        FilesError::UnsupportedEntryKind => "это не обычный файл",
        FilesError::EntryNotFound => "файл не найден в текущем списке",
        FilesError::PaneNotBound => "папка не открыта",
        _ => "не удалось открыть предпросмотр",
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

/// Проверка, допустимо ли имя компонента на целевой системе (Windows или Linux).
fn valid_on_dest(dest_profile: u64, name: &RawName) -> Result<(), String> {
    validate_raw_name_on_platform(name, name_platform(dest_profile)).map_err(|r| r.message_ru())
}

/// Валидация введённого человеком нового имени для копии.
fn validate_manual_name(dest_profile: u64, input: &str) -> Result<RawName, String> {
    validate_new_name(input, name_platform(dest_profile)).map_err(|r| r.message_ru())
}

/// Базовое имя для автоподбора свободного имени; при переносе на Windows заменяет недопустимые знаки.
fn auto_rename_base(dest_profile: u64, name: &RawName) -> RawName {
    if dest_profile != HERE || !cfg!(windows) || valid_on_dest(dest_profile, name).is_ok() {
        return name.clone();
    }
    let lossy = String::from_utf8_lossy(name.as_bytes());
    let mut cleaned: String = lossy
        .chars()
        .map(|c| {
            if c < ' ' || "<>:\"/\\|?*".contains(c) || c == '\u{FFFD}' {
                '_'
            } else {
                c
            }
        })
        .collect();
    while cleaned.ends_with([' ', '.']) {
        cleaned.pop();
    }
    if cleaned.is_empty() || cleaned == "." || cleaned == ".." {
        cleaned = "file".into();
    }
    // Сократить по UTF-16 с запасом под « (999)».
    let mut short = String::new();
    let mut units = 0usize;
    for ch in cleaned.chars() {
        let need = ch.len_utf16();
        if units + need > 240 {
            break;
        }
        short.push(ch);
        units += need;
    }
    let candidate = RawName::from_str_checked(&short)
        .unwrap_or_else(|_| RawName::from_str_checked("file").expect("базовое имя допустимо"));
    if valid_on_dest(dest_profile, &candidate).is_ok() {
        candidate
    } else {
        RawName::from_str_checked(&format!("{short}_copy"))
            .unwrap_or_else(|_| RawName::from_str_checked("file").expect("базовое имя допустимо"))
    }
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

fn is_same_file_target(plan: &TransferPlan, index: usize, target: &RawName) -> bool {
    let same_root = plan.source().profile == plan.dest().profile
        && plan.source().project == plan.dest().project
        && plan.source().root == plan.dest().root;
    if !same_root {
        return false;
    }
    let Some(item) = plan.items().get(index) else {
        return false;
    };
    plan.dest()
        .dir
        .join(target.clone())
        .is_ok_and(|path| path == item.source_path)
}

fn sibling_uses_target(plan: &TransferPlan, index: usize, target: &RawName) -> bool {
    plan.items()
        .iter()
        .any(|item| item.index != index && !item.is_skipped() && item.target_name == *target)
}

/// Короткая подсказка для пользователя, чем отличается необычное или похожее имя.
fn name_hint(raw: &RawName, ambiguous: bool) -> String {
    let mut parts = Vec::new();
    if !raw.is_valid_utf8() {
        parts.push("не UTF-8");
    } else if let Ok(text) = std::str::from_utf8(raw.as_bytes()) {
        if raw.has_control_chars() {
            parts.push("скрытые/упр. знаки");
        }
        if text.starts_with(' ') || text.ends_with(' ') {
            parts.push("пробел по краю");
        }
        if text
            .chars()
            .any(|c| matches!(c, '\u{0300}'..='\u{036F}' | '\u{3099}' | '\u{309A}'))
        {
            parts.push("комбинируемые знаки (NFD)");
        }
        let has_latin = text.chars().any(|c| c.is_ascii_alphabetic());
        let has_cyr = text.chars().any(|c| ('\u{0400}'..='\u{04FF}').contains(&c));
        if ambiguous {
            if has_latin && has_cyr {
                parts.push("латиница + кириллица");
            } else if has_cyr {
                parts.push("кириллица");
            } else if has_latin {
                parts.push("латиница/ASCII");
            }
        }
    }
    if raw.byte_len() > 128 {
        parts.push("длинное имя");
    }
    parts.join(", ")
}

fn host_from_labels(labels: &EndpointLabels) -> String {
    if labels.host_label == LOCAL_HOST {
        return LOCAL_HOST.into();
    }
    if !labels.user_label.is_empty()
        && let Some(rest) = labels
            .host_label
            .strip_prefix(&format!("{}@", labels.user_label))
    {
        return rest.to_string();
    }
    labels
        .host_label
        .split_once('@')
        .map_or_else(|| labels.host_label.clone(), |(_, h)| h.to_string())
}

fn carrier_endpoint(carrier: &VirtualCarrier) -> Option<EndpointView> {
    let from = carrier.source()?;
    let parent = carrier
        .items()
        .first()
        .and_then(|item| item.source_path.parent())
        .unwrap_or_else(RelPath::root);
    Some(EndpointView {
        address: from.labels.host_label.clone(),
        user: from.labels.user_label.clone(),
        host: host_from_labels(&from.labels),
        path: full_path(&from.labels.root_label, &parent),
    })
}

fn plan_from_endpoint(plan: &TransferPlan) -> EndpointView {
    let src = plan.source();
    let parent = plan
        .items()
        .first()
        .and_then(|item| item.source_path.parent())
        .unwrap_or_else(RelPath::root);
    EndpointView {
        address: src.labels.host_label.clone(),
        user: src.labels.user_label.clone(),
        host: host_from_labels(&src.labels),
        path: full_path(&src.labels.root_label, &parent),
    }
}

fn plan_to_endpoint(plan: &TransferPlan) -> EndpointView {
    let dst = plan.dest();
    EndpointView {
        address: dst.labels.host_label.clone(),
        user: dst.labels.user_label.clone(),
        host: host_from_labels(&dst.labels),
        path: full_path(&dst.labels.root_label, &dst.dir),
    }
}

fn pane_endpoint(desk: &Desk, side: usize) -> Option<EndpointView> {
    if let Some((_, info, path)) = &desk.opening[side] {
        return Some(EndpointView {
            address: info.address.clone(),
            user: info.user.clone(),
            host: info.host.clone(),
            path: path.clone(),
        });
    }
    let at = desk.panes.pane(SIDES[side]).location()?;
    Some(EndpointView {
        address: at.labels.host_label.clone(),
        user: at.labels.user_label.clone(),
        host: host_from_labels(&at.labels),
        path: full_path(&at.root.label, &at.path),
    })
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
    if let Some((profile, info, path)) = &desk.opening[side] {
        return json!({
            "open": true,
            "id": place_id(*profile),
            "address": info.address,
            "user": info.user,
            "host": info.host,
            "path": path,
            "status": "loading",
            "partial": false,
            "received_entries": 0,
            "error": "",
            "total": 0,
            "total_entries": 0,
            "chosen": 0,
            "filter": "",
            "sort": field,
            "descending": descending,
            "hidden": pane.show_hidden(),
            "can_up": false,
            "can_back": false,
            "cursor": 0,
            "rows": [],
            "deed": deed_view(desk.deeds[side].as_ref()),
        });
    }
    let Some(at) = pane.location() else {
        return json!({
            "open": false,
            "status": if trouble.is_some() { "error" } else { "" },
            "error": trouble.unwrap_or(""),
            "rows": [],
            "deed": deed_view(desk.deeds[side].as_ref()),
        });
    };
    let partial = matches!(pane.status(), DirStatus::Partial { .. });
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
    let received_entries = match pane.status() {
        DirStatus::Loading {
            received_entries, ..
        }
        | DirStatus::Partial {
            received_entries, ..
        } => *received_entries,
        _ => window.total_entries,
    };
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
            let full: String = row.raw_name.display_text_full().chars().take(512).collect();
            let hint = name_hint(&row.raw_name, row.visually_ambiguous);
            json!({
                "key": hex(&row.raw_name),
                "name": tag.map_or(row.display_name.clone(), |tag| format!("{} [{tag}]", row.display_name)),
                "display_name": row.display_name,
                "full_name": full,
                "visually_ambiguous": row.visually_ambiguous,
                "tag": tag.unwrap_or(""),
                "invalid_utf8": row.has_invalid_utf8,
                "control_chars": row.has_control_chars,
                "byte_len": row.raw_name.byte_len(),
                "name_hint": hint,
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
        "user": at.labels.user_label,
        "host": host_from_labels(&at.labels),
        "path": full_path(&at.root.label, &at.path),
        "status": status,
        "partial": partial,
        "received_entries": received_entries,
        "error": error,
        "total": window.total_visible,
        "total_entries": window.total_entries,
        "chosen": pane.selected_names().len(),
        "filter": pane.filter(),
        "sort": field,
        "descending": descending,
        "hidden": pane.show_hidden(),
        "can_up": pane.can_go_up(),
        "can_back": pane.can_go_back(),
        "cursor": pane.cursor_index().unwrap_or(0),
        "rows": rows,
        "deed": deed_view(desk.deeds[side].as_ref()),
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

fn preview_view(state: &PreviewState, request_error: Option<Trouble>) -> Value {
    match state {
        PreviewState::Idle => match request_error {
            Some(err) => json!({ "state": "error", "error": err }),
            None => json!({ "state": "" }),
        },
        PreviewState::Loading { .. } => json!({ "state": "loading" }),
        PreviewState::Error { kind, .. } => json!({
            "state": "error",
            "error": match kind {
                PreviewErrorKind::PermissionDenied => "нет доступа",
                PreviewErrorKind::NotFound => "его больше нет",
                PreviewErrorKind::Disconnected => "нет соединения",
                PreviewErrorKind::NotRegularFile | PreviewErrorKind::SymlinkDisplayOnly => "это не обычный файл",
                _ => "ошибка чтения",
            },
        }),
        PreviewState::Ready(file) => match &file.content {
            PreviewContent::Empty => json!({
                "state": "ready",
                "text": "",
                "cut": false,
                "empty": true,
                "size": 0,
                "shown_bytes": 0,
            }),
            PreviewContent::Text { text, .. } => json!({
                "state": "ready",
                "text": text,
                "cut": file.truncated,
                "empty": false,
                "size": file.total_size.map_or(-1, |n| n as i64),
                "shown_bytes": file.loaded_bytes as i64,
            }),
            PreviewContent::Binary {
                sample_hex,
                sampled_bytes,
            } => json!({
                "state": "binary",
                "hex": sample_hex,
                "sampled_bytes": *sampled_bytes as i64,
                "size": file.total_size.map_or(-1, |n| n as i64),
                "cut": file.truncated,
            }),
        },
    }
}

fn stale_reason_text(reason: StaleDecisionReason) -> &'static str {
    match reason {
        StaleDecisionReason::DestinationVersionChanged => {
            "файл изменился или исчез — выберите снова"
        }
        StaleDecisionReason::DestinationFileAppeared => "появился файл с этим именем",
        StaleDecisionReason::DestinationKindChanged => "появилась папка или ссылка",
    }
}

fn summarize_revalidation_block(plan: &TransferPlan) -> String {
    let mut version_changed = 0usize;
    let mut appeared = 0usize;
    let mut kind_changed = 0usize;
    for item in plan.items() {
        if let ConflictResolution::StaleDecision { reason } = item.resolution {
            match reason {
                StaleDecisionReason::DestinationVersionChanged => version_changed += 1,
                StaleDecisionReason::DestinationFileAppeared => appeared += 1,
                StaleDecisionReason::DestinationKindChanged => kind_changed += 1,
            }
        }
    }
    let mut reasons = Vec::new();
    if version_changed > 0 {
        reasons.push("файл на назначении изменился или исчез (прежнее согласие на замену снято)");
    }
    if appeared > 0 {
        reasons.push("в папке назначения появилось занятое имя");
    }
    if kind_changed > 0 {
        reasons.push("в папке назначения появилась папка или ссылка");
    }
    match plan.space_status() {
        SpaceStatus::Insufficient { .. } => {
            reasons.push("на назначении стало недостаточно свободного места");
        }
        SpaceStatus::SizeOverflow => {
            reasons.push("суммарный размер файлов превышает допустимый предел");
        }
        _ => {}
    }
    if reasons.is_empty() {
        if plan.active_item_count() == 0 {
            "Все файлы пропущены — копировать нечего.".into()
        } else {
            "Условия в папке назначения изменились — проверьте решения перед копированием.".into()
        }
    } else {
        format!(
            "Проверка перед стартом остановила копирование: {}. Выберите решение заново.",
            reasons.join("; ")
        )
    }
}

fn plan_items_json(plan: &TransferPlan, taken: &[bool]) -> Vec<Value> {
    let names_refs: Vec<&RawName> = plan.items().iter().map(|i| &i.source_name).collect();
    let src_ambig = mark_visually_ambiguous(&names_refs);
    let target_refs: Vec<&RawName> = plan.items().iter().map(|i| &i.target_name).collect();
    let tgt_ambig = mark_visually_ambiguous(&target_refs);

    plan.items()
        .iter()
        .enumerate()
        .map(|(idx, item)| {
            let is_taken = taken.get(idx).copied().unwrap_or(false)
                || item.conflict != PlanConflict::None
                || matches!(item.resolution, ConflictResolution::StaleDecision { .. });
            let stale_reason = match item.resolution {
                ConflictResolution::StaleDecision { reason } => stale_reason_text(reason),
                _ => "",
            };
            let is_stale = !stale_reason.is_empty();
            let choice = match &item.resolution {
                ConflictResolution::Skip => "skip",
                ConflictResolution::OverwriteVersion { .. } => "replace",
                ConflictResolution::Rename(_) if item.is_resolved() => {
                    if item.target_name != item.source_name {
                        "rename"
                    } else if is_taken {
                        "keep"
                    } else {
                        ""
                    }
                }
                ConflictResolution::ProceedClean if !is_taken => "",
                ConflictResolution::ProceedClean if item.is_resolved() => "keep",
                _ => "",
            };
            let (conflict_code, conflict_text) = match &item.conflict {
                PlanConflict::None if is_stale => ("stale", stale_reason),
                PlanConflict::None => ("", ""),
                PlanConflict::SameSourceAndDestination => ("same", "та же папка"),
                PlanConflict::DuplicateInSelection { .. } => ("duplicate", "повтор в списке"),
                PlanConflict::ExistsOnDestination { .. } => ("exists", "имя занято"),
                PlanConflict::BlockedByNonFile { existing_kind } => (
                    "blocked",
                    match existing_kind {
                        EntryKind::Directory => "занято папкой",
                        EntryKind::Symlink { .. } => "занято ссылкой",
                        _ => "недопустимое имя на назначении",
                    },
                ),
            };
            let orig_entry = plan.dest().existing.get(&item.source_name);
            let can_replace = !is_same_file_target(plan, idx, &item.source_name)
                && !sibling_uses_target(plan, idx, &item.source_name)
                && matches!(
                    orig_entry,
                    Some(entry) if entry.kind.is_regular_file() && entry.version.is_some()
                );
            let can_keep = is_taken
                && orig_entry.is_none()
                && !is_same_file_target(plan, idx, &item.source_name)
                && !sibling_uses_target(plan, idx, &item.source_name)
                && valid_on_dest(plan.dest().profile.0, &item.source_name).is_ok();
            let ambiguous = src_ambig.get(idx).copied().unwrap_or(false)
                || tgt_ambig.get(idx).copied().unwrap_or(false);
            let tag = if ambiguous
                || !item.source_name.is_valid_utf8()
                || item.source_name.has_control_chars()
            {
                item.source_name.raw_byte_tag()
            } else {
                String::new()
            };
            let hint = name_hint(&item.source_name, ambiguous);
            json!({
                "key": hex(&item.source_name),
                "name": item.source_name.display_text(),
                "full_name": item.source_name.display_text_full().chars().take(512).collect::<String>(),
                "size": item.size,
                "taken": is_taken,
                "choice": choice,
                "new_name": item.target_name.display_text(),
                "conflict": conflict_code,
                "conflict_text": conflict_text,
                "stale": is_stale,
                "stale_reason": stale_reason,
                "can_replace": can_replace,
                "can_keep": can_keep,
                "resolved": item.is_resolved(),
                "visually_ambiguous": ambiguous,
                "tag": tag,
                "invalid_utf8": !item.source_name.is_valid_utf8(),
                "control_chars": item.source_name.has_control_chars(),
                "name_hint": hint,
            })
        })
        .collect()
}

fn plan_space_tuple(plan: &TransferPlan) -> (i64, i64, bool) {
    match plan.space_status() {
        SpaceStatus::Sufficient {
            required_bytes,
            free_bytes,
        } => (required_bytes as i64, free_bytes as i64, false),
        SpaceStatus::Insufficient {
            required_bytes,
            free_bytes,
            ..
        } => (required_bytes as i64, free_bytes as i64, true),
        SpaceStatus::UnknownFreeSpace { required_bytes } => (required_bytes as i64, -1, false),
        SpaceStatus::SizeOverflow => (-1, -1, true),
    }
}

fn empty_endpoint_json() -> Value {
    json!({ "address": "", "user": "", "host": "", "path": "" })
}

fn plan_view(plan: Option<&Plan>) -> Value {
    let Some(Plan {
        side,
        from,
        to,
        state,
        ..
    }) = plan
    else {
        return json!({
            "state": "",
            "items": [],
            "ready": false,
            "checking": false,
            "error": "",
            "notice": "",
            "from": empty_endpoint_json(),
            "to": empty_endpoint_json(),
        });
    };
    let from_val = from
        .as_ref()
        .map_or_else(empty_endpoint_json, EndpointView::to_json);
    let to_val = to
        .as_ref()
        .map_or_else(empty_endpoint_json, EndpointView::to_json);
    match state {
        Planned::Asking => json!({
            "state": "asking",
            "side": side,
            "items": [],
            "ready": false,
            "checking": false,
            "error": "",
            "notice": "",
            "from": from_val,
            "to": to_val,
        }),
        Planned::Refused(error) => json!({
            "state": "refused",
            "side": side,
            "items": [],
            "ready": false,
            "checking": false,
            "error": error,
            "notice": "",
            "from": from_val,
            "to": to_val,
        }),
        Planned::Ready {
            plan,
            taken,
            notice,
            ..
        } => {
            let items = plan_items_json(plan, taken);
            let (need, free, short) = plan_space_tuple(plan);
            json!({
                "state": "ready",
                "side": side,
                "items": items,
                "need": need,
                "free": free,
                "short": short,
                "ready": plan.is_ready_to_start() && plan.active_item_count() > 0,
                "checking": false,
                "error": "",
                "notice": notice.as_deref().unwrap_or(""),
                "from": plan_from_endpoint(plan).to_json(),
                "to": plan_to_endpoint(plan).to_json(),
            })
        }
        Planned::Checking { plan, taken, .. } => {
            let items = plan_items_json(plan, taken);
            let (need, free, short) = plan_space_tuple(plan);
            json!({
                "state": "checking",
                "side": side,
                "items": items,
                "need": need,
                "free": free,
                "short": short,
                "ready": false,
                "checking": true,
                "error": "",
                "notice": "Проверяем папку назначения перед копированием…",
                "from": plan_from_endpoint(plan).to_json(),
                "to": plan_to_endpoint(plan).to_json(),
            })
        }
        Planned::Started(copy_id) => json!({
            "state": "started",
            "side": side,
            "transfer_id": *copy_id as i64,
            "items": [],
            "ready": false,
            "checking": false,
            "error": "",
            "notice": "",
            "from": from_val,
            "to": to_val,
        }),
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
                    "ответ сервера не пришёл — неизвестно, записан ли файл"
                }
                UncertainReason::TempIntactAwaitingCommitDecision => {
                    "проверено: на место файл ещё не встал, временная копия цела"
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

fn job_action_hint(status: &JobStatus) -> (&'static str, bool) {
    match status {
        JobStatus::Paused => ("resume", true),
        JobStatus::Interrupted {
            available_actions, ..
        } => {
            let act = if available_actions.contains(&PostInterruptAction::VerifyAndResume) {
                "resume"
            } else if available_actions.contains(&PostInterruptAction::ResolveDestinationConflict) {
                "conflict"
            } else if available_actions.contains(&PostInterruptAction::RestartWithUpdatedSource) {
                "restart_updated"
            } else if available_actions.contains(&PostInterruptAction::RestartFromScratch) {
                "restart"
            } else {
                ""
            };
            (
                act,
                available_actions.contains(&PostInterruptAction::Cancel),
            )
        }
        JobStatus::Uncertain {
            reason,
            available_actions,
        } => match reason {
            UncertainReason::CommitConfirmationLost => ("reconcile", false),
            UncertainReason::TempIntactAwaitingCommitDecision => (
                "confirm_commit",
                available_actions.contains(&PostInterruptAction::Cancel),
            ),
        },
        _ => ("", false),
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
            let (action, can_cancel) = job_action_hint(&job.status);
            files.push(json!({
                "job_id": job.id.0 as i64,
                "name": job.source_name.display_text(),
                "target_name": job.target_name.display_text(),
                "state": state,
                "note": note,
                "action": action,
                "can_cancel": can_cancel,
            }));
        }
    }
    let src_labels = copy.queue.source_labels();
    let dst_labels = copy.queue.dest_labels();
    let src_parent = copy
        .queue
        .jobs()
        .first()
        .and_then(|j| j.source_path.parent())
        .unwrap_or_else(RelPath::root);
    let (_, _, _, dst_dir) = copy.queue.dest_endpoint();
    let can_cancel = copy.queue.jobs().iter().any(|j| {
        !j.status.is_terminal()
            && !matches!(
                j.status,
                JobStatus::Reconciling
                    | JobStatus::Uncertain {
                        reason: UncertainReason::CommitConfirmationLost,
                        ..
                    }
            )
    });
    json!({
        "id": copy.id as i64,
        "from": src_labels.host_label,
        "from_user": src_labels.user_label,
        "from_host": host_from_labels(src_labels),
        "from_path": full_path(&src_labels.root_label, &src_parent),
        "to": dst_labels.host_label,
        "to_user": dst_labels.user_label,
        "to_host": host_from_labels(dst_labels),
        "to_path": full_path(&dst_labels.root_label, dst_dir),
        "done": sum.transferred_bytes,
        "total": sum.total_bytes,
        "count": sum.total_jobs - sum.skipped,
        "ready": sum.confirmed,
        "cancelled": sum.cancelled,
        "skipped": sum.skipped,
        "verifying": sum.verifying,
        "uncertain": sum.uncertain,
        "paused": sum.paused,
        "interrupted": sum.interrupted,
        "active": sum.queued + sum.transferring + sum.verifying > 0 && stuck == 0
            || sum.transferring + sum.verifying > 0,
        "busy": copy.busy,
        "stuck": stuck,
        "failed": failed,
        "can_resume": copy.queue.source_connected() && copy.queue.dest_connected(),
        "can_reconcile": copy.queue.dest_connected(),
        "can_cancel": can_cancel,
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
        // Чужой файл с этим именем не заменяется, копия получает свободное соседнее имя.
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
    fn of(job: &TransferJob, queue: &TransferQueue) -> Option<Self> {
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
        let dest_profile = queue.dest_endpoint().0.0;
        let base = auto_rename_base(dest_profile, &job.source_name);
        let used_in_queue = |cand: &RawName| {
            valid_on_dest(dest_profile, cand).is_err()
                || cand == &job.target_name
                || queue.jobs().iter().any(|other| {
                    other.id != job.id
                        && !matches!(other.status, JobStatus::Skipped | JobStatus::Cancelled)
                        && other.target_name == *cand
                })
        };
        let start = (2..1000)
            .find(|n| numbered(&base, *n).as_ref() == Some(&job.target_name))
            .map_or(2, |n| n + 1);
        let next_name = (start..1000)
            .filter_map(|n| numbered(&base, n))
            .find(|cand| !used_in_queue(cand));
        Some(Self {
            id: job.id,
            paused: job.status == JobStatus::Paused,
            actions,
            next_name,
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

    fn check_endpoints_alive(
        &self,
        source_attempt: AttemptId,
        dest_attempt: AttemptId,
    ) -> Result<(), Trouble> {
        let slots = held(&self.slots);
        if source_attempt.profile().0 != HERE {
            let alive = slots
                .get(&source_attempt.profile().0)
                .and_then(|s| s.open.as_ref())
                .is_some_and(|open| AttemptId::from(open.attempt) == source_attempt);
            if !alive {
                return Err(
                    "Соединение с источником прервалось или обновилось — откройте план заново",
                );
            }
        }
        if dest_attempt.profile().0 != HERE {
            let alive = slots
                .get(&dest_attempt.profile().0)
                .and_then(|s| s.open.as_ref())
                .is_some_and(|open| AttemptId::from(open.attempt) == dest_attempt);
            if !alive {
                return Err(
                    "Соединение с назначением прервалось или обновилось — откройте план заново",
                );
            }
        }
        Ok(())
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

    fn endpoint_info(&self, profile: u64) -> EndpointInfo {
        if profile == HERE {
            return EndpointInfo {
                address: LOCAL_HOST.into(),
                user: LOCAL_USER.into(),
                host: LOCAL_HOST.into(),
            };
        }
        held(&self.store)
            .as_ref()
            .and_then(|store| store.find(profile))
            .map(|server| {
                let host = if server.node.host.contains(':') {
                    format!("[{}]:{}", server.node.host, server.node.port)
                } else {
                    format!("{}:{}", server.node.host, server.node.port)
                };
                EndpointInfo {
                    address: server.node.label(),
                    user: server.node.user.clone(),
                    host,
                }
            })
            .unwrap_or_else(|| EndpointInfo {
                address: String::new(),
                user: String::new(),
                host: String::new(),
            })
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
        let info = self.endpoint_info(profile);
        let first = {
            let mut desk = held(&self.desk);
            if desk.asked[side] != number {
                return;
            }
            desk.opening[side] = None;
            desk.preview_error[side] = None;
            match opened {
                Err(error) => {
                    desk.trouble[side] = Some(error);
                    None
                }
                Ok((store, root, id, rel)) => {
                    desk.trouble[side] = None;
                    let labels = EndpointLabels::new(info.address, info.user, "", root.clone());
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

    /// Читает папку страницами. Уход из папки или начало нового открытия прекращает чтение.
    async fn load(self: Arc<Self>, side: usize, store: Store, first: PageRequest) {
        let mut request = Some(first);
        while let Some(ask) = request {
            let answer = store.page(&ask).await;
            request = {
                let mut desk = held(&self.desk);
                if desk.opening[side].is_some() {
                    None
                } else {
                    match desk.panes.apply_page(SIDES[side], answer) {
                        ApplyPageOutcome::Applied => {
                            desk.panes.request_next_page(SIDES[side]).ok().flatten()
                        }
                        _ => None,
                    }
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
        let (requests, verifications): (Vec<_>, Vec<_>) = {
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
            let reqs: Vec<_> = (0..2)
                .filter_map(|side| {
                    let request = desk
                        .panes
                        .rebind_attempt(SIDES[side], store.attempt())
                        .ok()??;
                    desk.trouble[side] = None;
                    desk.preview_error[side] = None;
                    Some((side, request))
                })
                .collect();
            let mut checks = Vec::new();
            for (side, &pane_side) in SIDES.iter().enumerate() {
                let open_dir_id = desk.panes.pane(pane_side).open_dir_id();
                let pane_still_same_dir = |root: &RootId, dir: &RelPath| {
                    desk.opening[side].is_none()
                        && desk.panes.pane(pane_side).location().is_some_and(|loc| {
                            loc.profile.0 == profile && loc.root.id == *root && loc.path == *dir
                        })
                };
                let should_verify = desk.deeds[side].as_ref().is_some_and(|d| {
                    d.profile == profile
                        && d.state == DeedState::Unknown
                        && d.verify.is_some()
                        && pane_still_same_dir(&d.root, &d.dir)
                });
                if should_verify && let Some(deed) = desk.deeds[side].as_mut() {
                    let verify = deed.verify.take().expect("проверено выше");
                    deed.attempt = store.attempt();
                    deed.open_dir_id = open_dir_id;
                    deed.note = "Связь вернулась — проверяем результат на диске…".into();
                    checks.push((side, deed.id, deed.root.clone(), deed.dir.clone(), verify));
                }
            }
            (reqs, checks)
        };
        self.tell(COPYING);
        for (side, request) in requests {
            self.tell(side);
            tokio::spawn(self.clone().load(side, store.clone(), request));
        }
        for (side, deed_id, root, dir, verify) in verifications {
            self.tell(side);
            tokio::spawn(
                self.clone()
                    .verify_deed(side, deed_id, store.clone(), root, dir, verify),
            );
        }
    }

    #[allow(clippy::too_many_arguments)]
    async fn run_single_deed(
        self: Arc<Self>,
        side: usize,
        deed_id: u64,
        what: DeedKind,
        profile: u64,
        attempt: AttemptId,
        root: RootId,
        dir: RelPath,
        from: Option<RawName>,
        target: RawName,
    ) {
        let store = match self.store(profile).await {
            Ok(store) if store.attempt() == attempt => store,
            Ok(_) => {
                let mut desk = held(&self.desk);
                if desk.deed_matches(side, deed_id, attempt, &root, &dir)
                    && let Some(deed) = desk.deeds[side].as_mut()
                {
                    deed.state = DeedState::Failed;
                    deed.failed = 1;
                    deed.verify = None;
                    deed.note = "Соединение обновилось — действие не отправлялось".into();
                }
                drop(desk);
                self.tell(side);
                return;
            }
            Err(msg) => {
                let mut desk = held(&self.desk);
                if desk.deed_matches(side, deed_id, attempt, &root, &dir)
                    && let Some(deed) = desk.deeds[side].as_mut()
                {
                    deed.state = DeedState::Failed;
                    deed.failed = 1;
                    deed.verify = None;
                    deed.note = format!("{msg} — действие не отправлялось");
                }
                drop(desk);
                self.tell(side);
                return;
            }
        };

        let result = match what {
            DeedKind::Mkdir => store.mkdir(&root, &dir, &target).await,
            DeedKind::Touch => store.touch(&root, &dir, &target).await,
            DeedKind::Rename => {
                let from_name = from.expect("rename всегда имеет исходное имя");
                store.rename_entry(&root, &dir, &from_name, &target).await
            }
            DeedKind::Remove => unreachable!("удаление идёт через run_remove"),
        };

        let mut refreshes: Vec<(usize, PageRequest)> = Vec::new();
        let mut notify = false;
        {
            let mut desk = held(&self.desk);
            match result {
                Ok(()) => {
                    if desk.deed_matches(side, deed_id, attempt, &root, &dir) {
                        let (show_hidden, filter) = {
                            let pane = desk.panes.pane(SIDES[side]);
                            (pane.show_hidden(), pane.filter().to_owned())
                        };
                        let hidden_by = entry_hidden_by(&target, show_hidden, &filter);
                        let disp = target.display_text();
                        let base_note = match what {
                            DeedKind::Mkdir => format!("Папка «{disp}» создана"),
                            DeedKind::Touch => format!("Файл «{disp}» создан"),
                            DeedKind::Rename => format!("Переименовано в «{disp}»"),
                            DeedKind::Remove => unreachable!(),
                        };
                        if let Some(deed) = desk.deeds[side].as_mut() {
                            deed.state = DeedState::Done;
                            deed.done = 1;
                            deed.failed = 0;
                            deed.verify = None;
                            deed.target_raw = Some(target.clone());
                            deed.hidden_by = hidden_by;
                            deed.base_done_note = base_note.clone();
                            deed.note = with_hidden_suffix(&base_note, hidden_by, &filter);
                        }
                        {
                            let pane = desk.panes.pane_mut(SIDES[side]);
                            pane.invalidate_current_cache();
                            pane.set_pending_cursor(target.clone());
                        }
                        if let Ok(req) = desk.panes.refresh(SIDES[side]) {
                            refreshes.push((side, req));
                        }
                        if let Some(peer) =
                            desk.refresh_same_dir_peer(side, profile, attempt, &root, &dir)
                        {
                            refreshes.push(peer);
                        }
                        notify = true;
                    }
                }
                Err(fault @ (Fault::NoReply | Fault::Disconnected)) => {
                    if let Some(deed) = desk.deeds[side].as_mut()
                        && deed.id == deed_id
                        && deed.attempt == attempt
                        && deed.root == root
                        && deed.dir == dir
                    {
                        if deed.state == DeedState::Working {
                            deed.state = DeedState::Unknown;
                            deed.note = if fault == Fault::NoReply {
                                "Сервер не ответил во время действия — итог неизвестен, повтор не запускался. После возврата связи проверим на диске.".into()
                            } else {
                                "Связь оборвалась во время действия — итог неизвестен, повтор не запускался. После возврата связи проверим на диске.".into()
                            };
                        }
                        notify = true;
                    }
                }
                Err(fault) => {
                    if desk.deed_matches(side, deed_id, attempt, &root, &dir) {
                        if let Some(deed) = desk.deeds[side].as_mut() {
                            deed.state = DeedState::Failed;
                            deed.failed = 1;
                            deed.verify = None;
                            deed.note = explain_deed(what, fault).into();
                        }
                        if matches!(fault, Fault::Missing | Fault::Exists) {
                            desk.panes.pane_mut(SIDES[side]).invalidate_current_cache();
                            if let Ok(req) = desk.panes.refresh(SIDES[side]) {
                                refreshes.push((side, req));
                            }
                        }
                        notify = true;
                    }
                }
            }
        }
        if notify {
            self.tell(side);
        }
        for (r_side, req) in refreshes {
            tokio::spawn(self.clone().follow(r_side, req));
        }
    }

    #[allow(clippy::too_many_arguments)]
    async fn run_remove(
        self: Arc<Self>,
        side: usize,
        deed_id: u64,
        profile: u64,
        attempt: AttemptId,
        root: RootId,
        dir: RelPath,
        targets: Vec<DeleteTarget>,
        cancel: Arc<AtomicBool>,
    ) {
        let store = match self.store(profile).await {
            Ok(store) if store.attempt() == attempt => store,
            Ok(_) => {
                let mut desk = held(&self.desk);
                if desk.deed_matches(side, deed_id, attempt, &root, &dir)
                    && let Some(deed) = desk.deeds[side].as_mut()
                {
                    deed.state = DeedState::Failed;
                    deed.failed = targets.len();
                    deed.cancel_batch = None;
                    deed.verify = None;
                    deed.note = "Соединение обновилось — удаление не начиналось".into();
                }
                drop(desk);
                self.tell(side);
                return;
            }
            Err(msg) => {
                let mut desk = held(&self.desk);
                if desk.deed_matches(side, deed_id, attempt, &root, &dir)
                    && let Some(deed) = desk.deeds[side].as_mut()
                {
                    deed.state = DeedState::Failed;
                    deed.failed = targets.len();
                    deed.cancel_batch = None;
                    deed.verify = None;
                    deed.note = format!("{msg} — удаление не начиналось");
                }
                drop(desk);
                self.tell(side);
                return;
            }
        };

        let total = targets.len();
        let mut removed_set = BTreeSet::new();
        let mut removed_details: Vec<DeedDetail> = Vec::new();
        let mut failed_details: Vec<DeedDetail> = Vec::new();
        let mut done_count = 0usize;
        let mut failed_total = 0usize;
        let mut stopped_early = 0usize;

        for (idx, target) in targets.iter().enumerate() {
            if cancel.load(Ordering::Acquire) {
                stopped_early = total - idx;
                break;
            }
            let pre_block = {
                let mut desk = held(&self.desk);
                let still_running = desk.deeds[side].as_ref().is_some_and(|d| {
                    d.id == deed_id && d.attempt == attempt && d.state == DeedState::Working
                });
                if !still_running {
                    return;
                }
                if let Some(reason) = desk.copy_conflict(profile, &root, &dir, &target.name, false)
                {
                    Some(reason)
                } else {
                    if let Some(deed) = desk.deeds[side].as_mut() {
                        deed.verify = Some(VerifyPending::Remove {
                            done_count,
                            failed_details: failed_details.clone(),
                            failed_total,
                            uncertain: target.clone(),
                            unsent_count: total - idx - 1,
                        });
                    }
                    None
                }
            };
            if let Some(reason) = pre_block {
                failed_total += 1;
                if failed_details.len() < SHOWN {
                    failed_details.push(DeedDetail {
                        name: target.display_name.clone(),
                        full_name: target.full_name.clone(),
                        kind: kind_label(&target.kind),
                        ok: false,
                        note: reason.into(),
                        tag: target.tag.clone(),
                        ambiguous: target.ambiguous,
                    });
                }
                continue;
            }

            let res = store
                .remove_entry(
                    &root,
                    &dir,
                    &target.name,
                    &target.kind,
                    target.version.as_ref(),
                )
                .await;

            match res {
                Ok(()) => {
                    removed_set.insert(target.name.clone());
                    done_count += 1;
                    if removed_details.len() < SHOWN {
                        removed_details.push(DeedDetail {
                            name: target.display_name.clone(),
                            full_name: target.full_name.clone(),
                            kind: kind_label(&target.kind),
                            ok: true,
                            note: "удалено".into(),
                            tag: target.tag.clone(),
                            ambiguous: target.ambiguous,
                        });
                    }
                    let mut desk = held(&self.desk);
                    if let Some(deed) = desk.deeds[side].as_mut()
                        && deed.id == deed_id
                        && deed.attempt == attempt
                        && deed.state == DeedState::Working
                    {
                        deed.done = done_count;
                        deed.failed = failed_total;
                    }
                    drop(desk);
                    self.tell(side);
                }
                Err(fault @ (Fault::NoReply | Fault::Disconnected)) => {
                    let unsent_count = total - idx - 1;
                    let mut details = failed_details.clone();
                    if details.len() < SHOWN {
                        details.push(DeedDetail {
                            name: target.display_name.clone(),
                            full_name: target.full_name.clone(),
                            kind: kind_label(&target.kind),
                            ok: false,
                            note: "связь оборвалась — итог неизвестен".into(),
                            tag: target.tag.clone(),
                            ambiguous: target.ambiguous,
                        });
                    }
                    let mut notify = false;
                    {
                        let mut desk = held(&self.desk);
                        if let Some(deed) = desk.deeds[side].as_mut()
                            && deed.id == deed_id
                            && deed.attempt == attempt
                            && deed.root == root
                            && deed.dir == dir
                        {
                            deed.state = DeedState::Unknown;
                            deed.done = done_count;
                            deed.failed = failed_total;
                            deed.cancel_batch = None;
                            deed.details = details;
                            deed.verify = Some(VerifyPending::Remove {
                                done_count,
                                failed_details,
                                failed_total,
                                uncertain: target.clone(),
                                unsent_count,
                            });
                            let lead = if fault == Fault::NoReply {
                                "Сервер не ответил"
                            } else {
                                "Связь оборвалась"
                            };
                            deed.note = if total == 1 {
                                format!(
                                    "{lead} при удалении «{}» — итог неизвестен, повтор не запускался. После возврата связи проверим на диске.",
                                    target.display_name
                                )
                            } else {
                                format!(
                                    "{lead} на «{}» — итог неизвестен (удалено до обрыва: {done_count}, не отправлялись: {unsent_count}, ошибок: {failed_total}). Повтор не запускался.",
                                    target.display_name
                                )
                            };
                            notify = true;
                        }
                    }
                    if notify {
                        self.tell(side);
                    }
                    return;
                }
                Err(fault) => {
                    failed_total += 1;
                    let reason = explain_deed(DeedKind::Remove, fault);
                    if failed_details.len() < SHOWN {
                        failed_details.push(DeedDetail {
                            name: target.display_name.clone(),
                            full_name: target.full_name.clone(),
                            kind: kind_label(&target.kind),
                            ok: false,
                            note: reason.into(),
                            tag: target.tag.clone(),
                            ambiguous: target.ambiguous,
                        });
                    }
                    let mut desk = held(&self.desk);
                    if let Some(deed) = desk.deeds[side].as_mut()
                        && deed.id == deed_id
                        && deed.attempt == attempt
                        && deed.state == DeedState::Working
                    {
                        deed.done = done_count;
                        deed.failed = failed_total;
                    }
                    drop(desk);
                    self.tell(side);
                }
            }
        }

        let mut combined_details = failed_details;
        for item in removed_details {
            if combined_details.len() >= SHOWN {
                break;
            }
            combined_details.push(item);
        }

        let mut refreshes: Vec<(usize, PageRequest)> = Vec::new();
        let mut notify = false;
        {
            let mut desk = held(&self.desk);
            if desk.deed_matches(side, deed_id, attempt, &root, &dir) {
                let neighbor = if !removed_set.is_empty() {
                    desk.panes
                        .pane(SIDES[side])
                        .neighbor_after_removing(&removed_set)
                } else {
                    None
                };
                if !removed_set.is_empty() {
                    let pane = desk.panes.pane_mut(SIDES[side]);
                    pane.invalidate_current_cache();
                    pane.clear_selection_keep_pending_cursor();
                    if let Some(nb) = neighbor {
                        pane.set_pending_cursor(nb);
                    }
                    if let Ok(req) = desk.panes.refresh(SIDES[side]) {
                        refreshes.push((side, req));
                    }
                    if let Some(peer) =
                        desk.refresh_same_dir_peer(side, profile, attempt, &root, &dir)
                    {
                        refreshes.push(peer);
                    }
                }
                if let Some(deed) = desk.deeds[side].as_mut() {
                    deed.done = done_count;
                    deed.failed = failed_total;
                    deed.cancel_batch = None;
                    deed.verify = None;
                    if failed_total == 0 && stopped_early == 0 {
                        deed.state = DeedState::Done;
                        deed.note = if total == 1 {
                            format!("Удалено: {}", deed.name)
                        } else {
                            format!("Удалено объектов: {done_count}")
                        };
                    } else if stopped_early > 0 {
                        deed.state = DeedState::Failed;
                        deed.note = format!(
                            "Удаление остановлено: удалено {done_count} из {total}, пропущено: {stopped_early}, ошибок: {failed_total}"
                        );
                    } else if total == 1 {
                        deed.state = DeedState::Failed;
                        deed.note = combined_details
                            .first()
                            .map(|d| d.note.clone())
                            .unwrap_or_else(|| "Не удалось удалить".into());
                    } else {
                        let first_err = combined_details
                            .first()
                            .map(|d| format!("{} — {}", d.name, d.note))
                            .unwrap_or_default();
                        deed.state = DeedState::Failed;
                        deed.note = format!(
                            "Удалено {done_count} из {total}, не удалось: {failed_total} ({first_err})"
                        );
                    }
                    deed.details = combined_details;
                }
                notify = true;
            }
        }
        if notify {
            self.tell(side);
        }
        for (r_side, req) in refreshes {
            tokio::spawn(self.clone().follow(r_side, req));
        }
    }

    async fn verify_deed(
        self: Arc<Self>,
        side: usize,
        deed_id: u64,
        store: Store,
        root: RootId,
        dir: RelPath,
        verify: VerifyPending,
    ) {
        let attempt = store.attempt();
        enum Verified {
            Done {
                note: String,
                focus: Option<RawName>,
                done_count: usize,
                failed_count: usize,
                details: Vec<DeedDetail>,
                need_refresh: bool,
            },
            Failed {
                note: String,
                done_count: usize,
                failed_count: usize,
                details: Vec<DeedDetail>,
                need_refresh: bool,
            },
            Unknown {
                note: String,
                keep_verify: Option<VerifyPending>,
            },
        }

        let outcome = match &verify {
            VerifyPending::Mkdir { name } => match store.stat_entry(&root, &dir, name).await {
                Ok(Some(EntryInfo {
                    kind: EntryKind::Directory,
                    ..
                })) => Verified::Done {
                    note: format!(
                        "После проверки на диске: папка «{}» создана",
                        name.display_text()
                    ),
                    focus: Some(name.clone()),
                    done_count: 1,
                    failed_count: 0,
                    details: Vec::new(),
                    need_refresh: true,
                },
                Ok(None) => Verified::Failed {
                    note: format!(
                        "После проверки на диске: папка «{}» не создана",
                        name.display_text()
                    ),
                    done_count: 0,
                    failed_count: 1,
                    details: Vec::new(),
                    need_refresh: false,
                },
                Ok(Some(_)) => Verified::Failed {
                    note: format!(
                        "После проверки на диске: имя «{}» занято другим объектом",
                        name.display_text()
                    ),
                    done_count: 0,
                    failed_count: 1,
                    details: Vec::new(),
                    need_refresh: false,
                },
                Err(_) => Verified::Unknown {
                    note: "Не удалось проверить результат на диске — итог неизвестен".into(),
                    keep_verify: Some(verify.clone()),
                },
            },
            VerifyPending::Touch { name } => match store.stat_entry(&root, &dir, name).await {
                Ok(Some(EntryInfo {
                    kind: EntryKind::RegularFile,
                    version: Some(v),
                })) if v.size == 0 => Verified::Done {
                    note: format!(
                        "После проверки на диске: пустой файл «{}» создан",
                        name.display_text()
                    ),
                    focus: Some(name.clone()),
                    done_count: 1,
                    failed_count: 0,
                    details: Vec::new(),
                    need_refresh: true,
                },
                Ok(Some(EntryInfo {
                    kind: EntryKind::RegularFile,
                    ..
                })) => Verified::Unknown {
                    note: format!(
                        "После проверки на диске: файл «{}» существует и не пуст — итог создания неизвестен",
                        name.display_text()
                    ),
                    keep_verify: None,
                },
                Ok(None) => Verified::Failed {
                    note: format!(
                        "После проверки на диске: файл «{}» не создан",
                        name.display_text()
                    ),
                    done_count: 0,
                    failed_count: 1,
                    details: Vec::new(),
                    need_refresh: false,
                },
                Ok(Some(_)) => Verified::Failed {
                    note: format!(
                        "После проверки на диске: имя «{}» занято папкой или ссылкой",
                        name.display_text()
                    ),
                    done_count: 0,
                    failed_count: 1,
                    details: Vec::new(),
                    need_refresh: false,
                },
                Err(_) => Verified::Unknown {
                    note: "Не удалось проверить результат на диске — итог неизвестен".into(),
                    keep_verify: Some(verify.clone()),
                },
            },
            VerifyPending::Rename {
                from,
                to,
                from_kind,
                from_version,
            } => {
                let (src, dst) = tokio::join!(
                    store.stat_entry(&root, &dir, from),
                    store.stat_entry(&root, &dir, to),
                );
                match (src, dst) {
                    (Ok(None), Ok(Some(to_info)))
                        if info_matches_snapshot(&to_info, from_kind, from_version.as_ref()) =>
                    {
                        Verified::Done {
                            note: format!(
                                "После проверки на диске: переименовано в «{}»",
                                to.display_text()
                            ),
                            focus: Some(to.clone()),
                            done_count: 1,
                            failed_count: 0,
                            details: Vec::new(),
                            need_refresh: true,
                        }
                    }
                    (Ok(Some(from_info)), Ok(None))
                        if info_matches_snapshot(&from_info, from_kind, from_version.as_ref()) =>
                    {
                        Verified::Failed {
                            note: format!(
                                "После проверки на диске: «{}» осталось под прежним именем, переименование не выполнилось",
                                from.display_text()
                            ),
                            done_count: 0,
                            failed_count: 1,
                            details: Vec::new(),
                            need_refresh: false,
                        }
                    }
                    (Err(_), _) | (_, Err(_)) => Verified::Unknown {
                        note: "Не удалось проверить переименование на диске — итог неизвестен".into(),
                        keep_verify: Some(verify.clone()),
                    },
                    _ => Verified::Unknown {
                        note: "После проверки на диске состояние изменилось — итог переименования неизвестен".into(),
                        keep_verify: None,
                    },
                }
            }
            VerifyPending::Remove {
                done_count,
                failed_details,
                failed_total,
                uncertain,
                unsent_count,
            } => match store.stat_entry(&root, &dir, &uncertain.name).await {
                Ok(None) => {
                    let total_done = *done_count + 1;
                    let mut details = failed_details.clone();
                    if details.len() < SHOWN {
                        details.push(DeedDetail {
                            name: uncertain.display_name.clone(),
                            full_name: uncertain.full_name.clone(),
                            kind: kind_label(&uncertain.kind),
                            ok: true,
                            note: "подтверждено на диске: удалено".into(),
                            tag: uncertain.tag.clone(),
                            ambiguous: uncertain.ambiguous,
                        });
                    }
                    if *failed_total == 0 && *unsent_count == 0 {
                        Verified::Done {
                            note: if total_done == 1 {
                                format!(
                                    "После проверки на диске: «{}» удалён",
                                    uncertain.display_name
                                )
                            } else {
                                format!("После проверки на диске: удалено ({total_done})")
                            },
                            focus: None,
                            done_count: total_done,
                            failed_count: 0,
                            details,
                            need_refresh: true,
                        }
                    } else {
                        Verified::Failed {
                            note: format!(
                                "После проверки на диске: «{}» удалён. Всего удалено: {total_done}, не удалялись после обрыва: {unsent_count}, ошибок: {failed_total}",
                                uncertain.display_name
                            ),
                            done_count: total_done,
                            failed_count: *failed_total,
                            details,
                            need_refresh: true,
                        }
                    }
                }
                Ok(Some(info))
                    if info_matches_snapshot(
                        &info,
                        &uncertain.kind,
                        uncertain.version.as_ref(),
                    ) =>
                {
                    let mut details = failed_details.clone();
                    if details.len() < SHOWN {
                        details.push(DeedDetail {
                            name: uncertain.display_name.clone(),
                            full_name: uncertain.full_name.clone(),
                            kind: kind_label(&uncertain.kind),
                            ok: false,
                            note: "остался на диске, удаление не выполнилось".into(),
                            tag: uncertain.tag.clone(),
                            ambiguous: uncertain.ambiguous,
                        });
                    }
                    let failed_now = *failed_total + 1;
                    let note = if *done_count == 0 && *unsent_count == 0 && *failed_total == 0 {
                        format!(
                            "После проверки на диске: «{}» остался на месте, удаление не выполнилось",
                            uncertain.display_name
                        )
                    } else {
                        format!(
                            "После проверки на диске: «{}» остался на месте. Удалено до обрыва: {done_count}, не удалялись: {unsent_count}, ошибок: {failed_now}",
                            uncertain.display_name
                        )
                    };
                    Verified::Failed {
                        note,
                        done_count: *done_count,
                        failed_count: failed_now,
                        details,
                        need_refresh: *done_count > 0,
                    }
                }
                Ok(Some(_)) => Verified::Unknown {
                    note: format!(
                        "После проверки на диске: «{}» изменился — итог удаления неизвестен",
                        uncertain.display_name
                    ),
                    keep_verify: None,
                },
                Err(_) => Verified::Unknown {
                    note: "Не удалось проверить удаление на диске — итог неизвестен".into(),
                    keep_verify: Some(verify.clone()),
                },
            },
        };

        let mut refresh_req: Option<PageRequest> = None;
        let mut notify = false;
        {
            let mut desk = held(&self.desk);
            if desk.deed_matches(side, deed_id, attempt, &root, &dir) {
                let (show_hidden, filter) = {
                    let pane = desk.panes.pane(SIDES[side]);
                    (pane.show_hidden(), pane.filter().to_owned())
                };
                match outcome {
                    Verified::Done {
                        note,
                        focus,
                        done_count,
                        failed_count,
                        details,
                        need_refresh,
                    } => {
                        let hidden_by = focus.as_ref().map_or(DeedHiddenBy::None, |n| {
                            entry_hidden_by(n, show_hidden, &filter)
                        });
                        if let Some(deed) = desk.deeds[side].as_mut() {
                            deed.state = DeedState::Done;
                            deed.done = done_count;
                            deed.failed = failed_count;
                            deed.details = details;
                            deed.verify = None;
                            deed.target_raw = focus.clone();
                            deed.hidden_by = hidden_by;
                            deed.base_done_note = note.clone();
                            deed.note = with_hidden_suffix(&note, hidden_by, &filter);
                        }
                        if let Some(target) = focus {
                            let pane = desk.panes.pane_mut(SIDES[side]);
                            if let Some(pos) = pane.visible_position(&target) {
                                pane.move_cursor(pos);
                            } else {
                                pane.set_pending_cursor(target);
                                if need_refresh {
                                    pane.invalidate_current_cache();
                                    refresh_req = desk.panes.refresh(SIDES[side]).ok();
                                }
                            }
                        } else if need_refresh {
                            desk.panes.pane_mut(SIDES[side]).invalidate_current_cache();
                            refresh_req = desk.panes.refresh(SIDES[side]).ok();
                        }
                    }
                    Verified::Failed {
                        note,
                        done_count,
                        failed_count,
                        details,
                        need_refresh,
                    } => {
                        if let Some(deed) = desk.deeds[side].as_mut() {
                            deed.state = DeedState::Failed;
                            deed.done = done_count;
                            deed.failed = failed_count;
                            deed.details = details;
                            deed.verify = None;
                            deed.note = note;
                        }
                        if need_refresh {
                            desk.panes.pane_mut(SIDES[side]).invalidate_current_cache();
                            refresh_req = desk.panes.refresh(SIDES[side]).ok();
                        }
                    }
                    Verified::Unknown { note, keep_verify } => {
                        if let Some(deed) = desk.deeds[side].as_mut() {
                            deed.state = DeedState::Unknown;
                            deed.verify = keep_verify;
                            deed.note = note;
                        }
                    }
                }
                notify = true;
            }
        }
        if notify {
            self.tell(side);
        }
        if let Some(req) = refresh_req {
            tokio::spawn(self.clone().follow(side, req));
        }
    }

    async fn look(self: Arc<Self>, side: usize, request: rootrunner_files::PreviewRequest) {
        let answer = match self.store(request.attempt.profile().0).await {
            Ok(store) => store.preview(&request).await,
            Err(_) => PreviewResponse {
                request_id: request.request_id,
                attempt: request.attempt,
                path: request.path.clone(),
                payload: PreviewPayload::Error {
                    kind: PreviewErrorKind::Disconnected,
                    message: NO_LINK.into(),
                },
            },
        };
        held(&self.desk).panes.apply_preview(SIDES[side], answer);
        self.tell(side);
    }

    async fn plan(self: Arc<Self>, side: usize, number: u64, carrier_gen: u64) {
        let state = match self.prepare(side, carrier_gen).await {
            Ok(state) => state,
            Err(error) => Planned::Refused(error),
        };
        {
            let mut desk = held(&self.desk);
            match &mut desk.plan {
                Some(plan) if plan.number == number => {
                    if let Planned::Ready { plan: built, .. } = &state {
                        plan.from = Some(plan_from_endpoint(built));
                        plan.to = Some(plan_to_endpoint(built));
                    }
                    plan.state = state;
                }
                _ => return,
            }
        }
        self.tell(COPYING);
    }

    async fn prepare(&self, side: usize, carrier_gen: u64) -> Result<Planned, Trouble> {
        let (from, at, names, dest_asked) = {
            let desk = held(&self.desk);
            if desk.carrier_gen != carrier_gen {
                return Err("Содержимое флешки изменилось — откройте план заново");
            }
            if desk.opening[side].is_some() {
                return Err("Панель назначения ещё открывается — подождите");
            }
            let from = desk.carrier.source().cloned().ok_or("Флешка пуста")?;
            let pane = desk.panes.pane(SIDES[side]);
            if matches!(pane.status(), DirStatus::Stale { .. }) {
                return Err(NO_LINK);
            }
            let at = pane
                .location()
                .cloned()
                .ok_or("В этой панели не открыта папка")?;
            let names: Vec<_> = desk
                .carrier
                .items()
                .iter()
                .map(|item| item.name.clone())
                .collect();
            (from, at, names, desk.asked[side])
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
        dest.add_root(at.root.id.clone(), at.root.id.as_str())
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
        if desk.carrier_gen != carrier_gen {
            return Err("Содержимое флешки изменилось — откройте план заново");
        }
        desk.verify_dest_pane_matches(side, dest.attempt(), &at.root.id, &at.path, dest_asked)?;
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
            dest_asked,
            notice: None,
            source,
            dest,
        })
    }

    #[allow(clippy::too_many_arguments)]
    async fn verify_and_start(
        self: Arc<Self>,
        plan_number: u64,
        check_number: u64,
        side: usize,
        carrier_gen: u64,
        dest_asked: u64,
        dest_store: Store,
        dest_project: ProjectId,
        dest_root: RootId,
        dest_dir: RelPath,
        dest_labels: EndpointLabels,
        names_to_check: Vec<RawName>,
        source_attempt: AttemptId,
        dest_attempt: AttemptId,
    ) {
        #[cfg(test)]
        {
            let gate = held(&self.desk).recheck_gate.clone();
            if let Some((entered, release)) = gate {
                entered.notify_one();
                release.notified().await;
            }
        }

        let fresh = dest_store
            .destination(
                dest_project,
                dest_root.clone(),
                dest_dir.clone(),
                dest_labels,
                &names_to_check,
            )
            .await;
        let endpoints_ok = self.check_endpoints_alive(source_attempt, dest_attempt);

        let mut refresh_req: Option<(usize, PageRequest)> = None;
        {
            let mut desk = held(&self.desk);
            let still_same = matches!(
                &desk.plan,
                Some(Plan {
                    number,
                    side: plan_side,
                    carrier_gen: plan_gen,
                    state: Planned::Checking {
                        check_number: current_check,
                        ..
                    },
                    ..
                }) if *number == plan_number
                    && *plan_side == side
                    && *plan_gen == carrier_gen
                    && *current_check == check_number
            );
            if !still_same {
                return;
            }

            let refusal = if desk.carrier_gen != carrier_gen {
                Some("Содержимое флешки изменилось — откройте план заново")
            } else if let Err(reason) =
                desk.verify_dest_pane_matches(side, dest_attempt, &dest_root, &dest_dir, dest_asked)
            {
                Some(reason)
            } else {
                endpoints_ok.err()
            };

            if let Some(reason) = refusal {
                if let Some(plan) = &mut desk.plan {
                    plan.state = Planned::Refused(reason);
                }
            } else {
                match fresh {
                    Err(fault) => {
                        if let Some(plan) = &mut desk.plan {
                            plan.state = Planned::Refused(explain(fault));
                        }
                    }
                    Ok(fresh_ctx) => {
                        let Some(mut plan_wrap) = desk.plan.take() else {
                            return;
                        };
                        let Planned::Checking {
                            mut plan,
                            mut taken,
                            dest_asked,
                            source,
                            dest,
                            ..
                        } = plan_wrap.state
                        else {
                            desk.plan = Some(plan_wrap);
                            return;
                        };

                        plan.revalidate_destination(fresh_ctx.existing, fresh_ctx.free_bytes);
                        if taken.len() < plan.items().len() {
                            taken.resize(plan.items().len(), false);
                        }
                        for (idx, item) in plan.items().iter().enumerate() {
                            if item.conflict != PlanConflict::None
                                || matches!(
                                    item.resolution,
                                    ConflictResolution::StaleDecision { .. }
                                )
                            {
                                taken[idx] = true;
                            }
                        }

                        if !plan.is_ready_to_start() || plan.active_item_count() == 0 {
                            let notice = summarize_revalidation_block(&plan);
                            plan_wrap.from = Some(plan_from_endpoint(&plan));
                            plan_wrap.to = Some(plan_to_endpoint(&plan));
                            plan_wrap.state = Planned::Ready {
                                plan,
                                taken,
                                dest_asked,
                                notice: Some(notice),
                                source,
                                dest,
                            };
                            desk.plan = Some(plan_wrap);
                            if desk.opening[side].is_none()
                                && let Ok(req) = desk.panes.refresh(SIDES[side])
                            {
                                refresh_req = Some((side, req));
                            }
                        } else {
                            let id = desk.number();
                            let limits = TransferLimits {
                                chunk_size_bytes: 256 * 1024,
                                ..TransferLimits::default()
                            };
                            match TransferQueue::from_plan(
                                TransferId(id),
                                desk.carrier.id(),
                                &plan,
                                limits,
                            ) {
                                Ok(mut queue) => {
                                    queue.start();
                                    let courier =
                                        Arc::new(Courier::new(source.clone(), dest.clone()));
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
                                    plan_wrap.state = Planned::Started(id);
                                    desk.plan = Some(plan_wrap);
                                    tokio::spawn(drive(Arc::downgrade(&self), id, courier, wake));
                                }
                                Err(_) => {
                                    plan_wrap.state = Planned::Ready {
                                        plan,
                                        taken,
                                        dest_asked,
                                        notice: Some(
                                            "Не удалось запустить копирование — проверьте план"
                                                .into(),
                                        ),
                                        source,
                                        dest,
                                    };
                                    desk.plan = Some(plan_wrap);
                                }
                            }
                        }
                    }
                }
            }
        }
        if let Some((refresh_side, req)) = refresh_req {
            tokio::spawn(self.clone().follow(refresh_side, req));
        }
        self.tell(COPYING);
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
        let info = self.shared.endpoint_info(profile);
        let number = {
            let mut desk = held(&self.shared.desk);
            if desk.working(side) {
                return;
            }
            let number = desk.number();
            desk.asked[side] = number;
            desk.trouble[side] = None;
            desk.preview_error[side] = None;
            desk.deeds[side] = None;
            desk.opening[side] = Some((profile, info, path.clone()));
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
            if desk.opening[side].is_some() || what != "refresh" && desk.working(side) {
                return false;
            }
            desk.trouble[side] = None;
            desk.preview_error[side] = None;
            if what != "refresh" {
                desk.deeds[side] = None;
            }
            let (panes, at) = (&mut desk.panes, SIDES[side]);
            match what {
                "enter" => unhex(key).and_then(|name| panes.enter_dir(at, &name).ok()),
                "up" => panes.go_up(at).ok().flatten(),
                "back" => match panes.go_back(at) {
                    BackOutcome::ReloadRequired { request, .. } => Some(request),
                    BackOutcome::RestoredFromCache { .. } => {
                        // Кэш уже восстановил панель. Сетевого ответа с уведомлением не будет.
                        drop(desk);
                        self.shared.tell(side);
                        return true;
                    }
                    BackOutcome::AtStart => None,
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
        let mut desk = held(&self.shared.desk);
        desk.preview_error[side] = None;
        desk.panes.pane_mut(SIDES[side]).move_cursor(index);
    }

    pub fn files_pick(&self, side: usize, index: usize, mode: &str) {
        let mut desk = held(&self.shared.desk);
        desk.preview_error[side] = None;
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
                // Без отметок отсчёт идёт от курсора (или первой видимой строки, если курсор ещё не ставили).
                if pane.selected_names().is_empty()
                    && let Some(from) = pane
                        .cursor()
                        .cloned()
                        .or_else(|| pane.visible_name(0).cloned())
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
        desk.update_deed_visibility(side);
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
        desk.update_deed_visibility(side);
    }

    pub fn files_preview(&self, side: usize, key: &str) {
        let request = {
            let mut desk = held(&self.shared.desk);
            desk.preview_error[side] = None;
            match unhex(key) {
                None => {
                    desk.preview_error[side] = Some("неверный идентификатор файла");
                    None
                }
                Some(name) => match desk.panes.request_preview(SIDES[side], &name) {
                    Ok(req) => Some(req),
                    Err(err) => {
                        desk.preview_error[side] = Some(preview_request_error(&err));
                        None
                    }
                },
            }
        };
        if let Some(request) = request {
            self.runtime.spawn(self.shared.clone().look(side, request));
        } else {
            self.shared.tell(side);
        }
    }

    /// Изменить сами файлы: mkdir, touch, rename, remove, confirm, cancel.
    /// Ответ сразу: `{ok, note}`. Ход и итог приходят в `files_view.deed`.
    pub fn files_do(&self, side: usize, what: &str, key: &str, text: &str) -> Value {
        let err = |note: &str| json!({ "ok": false, "note": note });
        let ok = |note: &str| json!({ "ok": true, "note": note });

        match what {
            "cancel" => {
                let (reply, notify) = {
                    let mut desk = held(&self.shared.desk);
                    let Some(deed) = desk.deeds[side].as_mut() else {
                        return ok("");
                    };
                    match deed.state {
                        DeedState::Asking
                        | DeedState::Done
                        | DeedState::Failed
                        | DeedState::Unknown => {
                            desk.deeds[side] = None;
                            (ok(""), true)
                        }
                        DeedState::Working => {
                            if let Some(flag) = deed.cancel_batch.as_ref() {
                                flag.store(true, Ordering::Release);
                                (ok("Останавливаем удаление после текущего объекта"), false)
                            } else {
                                (err("Действие уже отправлено, дождитесь ответа"), false)
                            }
                        }
                    }
                };
                if notify {
                    self.shared.tell(side);
                }
                return reply;
            }
            "confirm" => {
                let spawn_args = {
                    let mut desk = held(&self.shared.desk);
                    let Some(deed) = desk.deeds[side].as_ref() else {
                        return err("Нет действия, ожидающего подтверждения");
                    };
                    if deed.state != DeedState::Asking || deed.what != DeedKind::Remove {
                        return err("Нет удаления, ожидающего подтверждения");
                    }
                    let (deed_id, profile, attempt, open_dir_id, asked_seq, root, dir) = (
                        deed.id,
                        deed.profile,
                        deed.attempt,
                        deed.open_dir_id,
                        deed.asked_seq,
                        deed.root.clone(),
                        deed.dir.clone(),
                    );
                    let pane_ok = desk.opening[side].is_none()
                        && desk.asked[side] == asked_seq
                        && desk.trouble[side].is_none()
                        && {
                            let pane = desk.panes.pane(SIDES[side]);
                            !matches!(pane.status(), DirStatus::Stale { .. })
                                && pane.open_dir_id() == open_dir_id
                                && pane.location().is_some_and(|loc| {
                                    loc.profile.0 == profile
                                        && loc.attempt == attempt
                                        && loc.root.id == root
                                        && loc.path == dir
                                })
                        };
                    if !pane_ok {
                        if let Some(d) = desk.deeds[side].as_mut() {
                            d.pending_delete = None;
                            d.state = DeedState::Failed;
                            d.note =
                                "Папка или соединение сменились после вопроса — удаление отменено"
                                    .into();
                        }
                        drop(desk);
                        self.shared.tell(side);
                        return err(
                            "Папка или соединение сменились после вопроса — удаление отменено",
                        );
                    }
                    let targets = desk.deeds[side]
                        .as_ref()
                        .and_then(|d| d.pending_delete.clone())
                        .unwrap_or_default();
                    if targets.is_empty() {
                        return err("Список удаления пуст");
                    }
                    for t in &targets {
                        if let Some(reason) =
                            desk.copy_conflict(profile, &root, &dir, &t.name, false)
                        {
                            if let Some(d) = desk.deeds[side].as_mut() {
                                d.pending_delete = None;
                                d.state = DeedState::Failed;
                                d.note = reason.into();
                            }
                            drop(desk);
                            self.shared.tell(side);
                            return err(reason);
                        }
                    }
                    let cancel = Arc::new(AtomicBool::new(false));
                    if let Some(d) = desk.deeds[side].as_mut() {
                        d.pending_delete = None;
                        d.state = DeedState::Working;
                        d.done = 0;
                        d.failed = 0;
                        d.cancel_batch = Some(cancel.clone());
                        d.note = if targets.len() == 1 {
                            format!("Удаляем «{}»…", targets[0].display_name)
                        } else {
                            format!("Удаляем (0 из {})…", targets.len())
                        };
                    }
                    (deed_id, profile, attempt, root, dir, targets, cancel)
                };
                self.shared.tell(side);
                let (deed_id, profile, attempt, root, dir, targets, cancel) = spawn_args;
                self.runtime.spawn(
                    self.shared
                        .clone()
                        .run_remove(side, deed_id, profile, attempt, root, dir, targets, cancel),
                );
                return ok("");
            }
            "mkdir" | "touch" | "rename" | "remove" => {}
            _ => return err("Неизвестное действие"),
        }

        // Общая проверка состояния панели и формирование снимка контекста.
        let mut desk = held(&self.shared.desk);
        if desk.opening[side].is_some() {
            return err("Папка ещё открывается — подождите");
        }
        if desk.working(side) {
            return err("Подождите окончания предыдущего действия в этой панели");
        }
        let pane = desk.panes.pane(SIDES[side]);
        if matches!(pane.status(), DirStatus::Stale { .. }) {
            return err("Связь с сервером потеряна — переподключитесь и повторите");
        }
        if matches!(
            pane.status(),
            DirStatus::PermissionDenied { .. } | DirStatus::Error { .. }
        ) || desk.trouble[side].is_some()
        {
            return err("В этой папке нельзя выполнять действия: сначала откройте её без ошибки");
        }
        let Some(at) = pane.location().cloned() else {
            return err("В этой панели не открыта папка");
        };
        let profile = at.profile.0;
        let attempt = at.attempt;
        let open_dir_id = pane.open_dir_id();
        let asked_seq = desk.asked[side];
        let root = at.root.id.clone();
        let dir = at.path.clone();
        let host = host_from_labels(&at.labels);
        let user = at.labels.user_label.clone();
        let is_root = profile != HERE && user == "root";
        let path = full_path(&at.root.label, &dir);
        let place = if profile == HERE {
            format!("{LOCAL_HOST} · {path}")
        } else {
            format!("{} · {path}", at.labels.host_label)
        };
        let platform = name_platform(profile);

        match what {
            "mkdir" | "touch" => {
                let kind = if what == "mkdir" {
                    DeedKind::Mkdir
                } else {
                    DeedKind::Touch
                };
                let new_name = match validate_new_name(text, platform) {
                    Ok(name) => name,
                    Err(reject) => return err(&reject.message_ru()),
                };
                if let Some(reason) = desk.copy_conflict(profile, &root, &dir, &new_name, true) {
                    return err(reason);
                }
                let deed_id = desk.number();
                let disp = new_name.display_text();
                let verify = if kind == DeedKind::Mkdir {
                    VerifyPending::Mkdir {
                        name: new_name.clone(),
                    }
                } else {
                    VerifyPending::Touch {
                        name: new_name.clone(),
                    }
                };
                desk.deeds[side] = Some(Deed {
                    id: deed_id,
                    what: kind,
                    state: DeedState::Working,
                    profile,
                    attempt,
                    open_dir_id,
                    asked_seq,
                    root: root.clone(),
                    dir: dir.clone(),
                    host,
                    user,
                    is_root,
                    path,
                    place,
                    name: disp.clone(),
                    from_name: String::new(),
                    target_raw: Some(new_name.clone()),
                    names: vec![disp.clone()],
                    count: 1,
                    done: 0,
                    failed: 0,
                    files: usize::from(kind == DeedKind::Touch),
                    dirs: usize::from(kind == DeedKind::Mkdir),
                    links: 0,
                    other: 0,
                    hidden_by: DeedHiddenBy::None,
                    base_done_note: String::new(),
                    note: if kind == DeedKind::Mkdir {
                        format!("Создаём папку «{disp}»…")
                    } else {
                        format!("Создаём файл «{disp}»…")
                    },
                    details: Vec::new(),
                    pending_delete: None,
                    cancel_batch: None,
                    verify: Some(verify),
                });
                drop(desk);
                self.shared.tell(side);
                self.runtime.spawn(self.shared.clone().run_single_deed(
                    side, deed_id, kind, profile, attempt, root, dir, None, new_name,
                ));
                ok("")
            }
            "rename" => {
                let Some(old_name) = unhex(key) else {
                    return err("Неверный ключ записи для переименования");
                };
                let Some(entry) = desk
                    .panes
                    .pane(SIDES[side])
                    .entry_by_name(&old_name)
                    .cloned()
                else {
                    return err("Запись не найдена в текущей папке");
                };
                let new_name = match validate_new_name(text, platform) {
                    Ok(name) => name,
                    Err(reject) => return err(&reject.message_ru()),
                };
                if new_name == old_name {
                    return err("Новое имя совпадает с прежним");
                }
                if let Some(reason) = desk.copy_conflict(profile, &root, &dir, &old_name, false) {
                    return err(reason);
                }
                if let Some(reason) = desk.copy_conflict(profile, &root, &dir, &new_name, true) {
                    return err(reason);
                }
                let deed_id = desk.number();
                let from_disp = old_name.display_text();
                let to_disp = new_name.display_text();
                let verify = VerifyPending::Rename {
                    from: old_name.clone(),
                    to: new_name.clone(),
                    from_kind: entry.kind.clone(),
                    from_version: entry.file_version(),
                };
                desk.deeds[side] = Some(Deed {
                    id: deed_id,
                    what: DeedKind::Rename,
                    state: DeedState::Working,
                    profile,
                    attempt,
                    open_dir_id,
                    asked_seq,
                    root: root.clone(),
                    dir: dir.clone(),
                    host,
                    user,
                    is_root,
                    path,
                    place,
                    name: to_disp.clone(),
                    from_name: from_disp.clone(),
                    target_raw: Some(new_name.clone()),
                    names: vec![to_disp.clone()],
                    count: 1,
                    done: 0,
                    failed: 0,
                    files: usize::from(entry.kind.is_regular_file()),
                    dirs: usize::from(entry.kind.is_dir()),
                    links: usize::from(entry.kind.is_symlink()),
                    other: usize::from(matches!(entry.kind, EntryKind::Unknown)),
                    hidden_by: DeedHiddenBy::None,
                    base_done_note: String::new(),
                    note: format!("Переименовываем «{from_disp}» в «{to_disp}»…"),
                    details: Vec::new(),
                    pending_delete: None,
                    cancel_batch: None,
                    verify: Some(verify),
                });
                drop(desk);
                self.shared.tell(side);
                self.runtime.spawn(self.shared.clone().run_single_deed(
                    side,
                    deed_id,
                    DeedKind::Rename,
                    profile,
                    attempt,
                    root,
                    dir,
                    Some(old_name),
                    new_name,
                ));
                ok("")
            }
            "remove" => {
                let raw_targets: Vec<RawName> = if !key.is_empty() {
                    let Some(name) = unhex(key) else {
                        return err("Неверный ключ записи для удаления");
                    };
                    vec![name]
                } else {
                    let pane = desk.panes.pane(SIDES[side]);
                    if !pane.selected_names().is_empty() {
                        pane.ordered_selected_names()
                    } else if let Some(cur) = pane.cursor().cloned() {
                        vec![cur]
                    } else {
                        return err("Выберите файл или папку для удаления");
                    }
                };
                if raw_targets.is_empty() {
                    return err("Выберите файл или папку для удаления");
                }
                if raw_targets.len() > MAX_DEED_DELETE_BATCH {
                    return err(&format!(
                        "За один раз можно удалить не больше {MAX_DEED_DELETE_BATCH} объектов (выбрано {})",
                        raw_targets.len()
                    ));
                }

                let name_refs: Vec<&RawName> = raw_targets.iter().collect();
                let ambig_flags = mark_visually_ambiguous(&name_refs);

                let mut targets = Vec::with_capacity(raw_targets.len());
                let (mut files, mut dirs, mut links, mut other) = (0usize, 0usize, 0usize, 0usize);
                for (i, raw_name) in raw_targets.into_iter().enumerate() {
                    if let Some(reason) = desk.copy_conflict(profile, &root, &dir, &raw_name, false)
                    {
                        return err(reason);
                    }
                    let Some(entry) = desk
                        .panes
                        .pane(SIDES[side])
                        .entry_by_name(&raw_name)
                        .cloned()
                    else {
                        return err("Запись не найдена в текущей папке");
                    };
                    match entry.kind {
                        EntryKind::RegularFile => files += 1,
                        EntryKind::Directory => dirs += 1,
                        EntryKind::Symlink { .. } => links += 1,
                        EntryKind::Unknown => other += 1,
                    }
                    let ambiguous = ambig_flags.get(i).copied().unwrap_or(false);
                    let tag =
                        if ambiguous || !raw_name.is_valid_utf8() || raw_name.has_control_chars() {
                            raw_name.raw_byte_tag()
                        } else {
                            String::new()
                        };
                    targets.push(DeleteTarget {
                        display_name: raw_name.display_text(),
                        full_name: raw_name.display_text_full().chars().take(512).collect(),
                        version: entry.file_version(),
                        kind: entry.kind,
                        name: raw_name,
                        tag,
                        ambiguous,
                    });
                }

                let deed_id = desk.number();
                let count = targets.len();
                let first_name = targets[0].display_name.clone();
                let names: Vec<String> = targets
                    .iter()
                    .take(SHOWN)
                    .map(|t| t.display_name.clone())
                    .collect();
                let details: Vec<DeedDetail> = targets
                    .iter()
                    .take(SHOWN)
                    .map(|t| DeedDetail {
                        name: t.display_name.clone(),
                        full_name: t.full_name.clone(),
                        kind: kind_label(&t.kind),
                        ok: true,
                        note: String::new(),
                        tag: t.tag.clone(),
                        ambiguous: t.ambiguous,
                    })
                    .collect();

                desk.deeds[side] = Some(Deed {
                    id: deed_id,
                    what: DeedKind::Remove,
                    state: DeedState::Asking,
                    profile,
                    attempt,
                    open_dir_id,
                    asked_seq,
                    root,
                    dir,
                    host,
                    user,
                    is_root,
                    path,
                    place,
                    name: first_name,
                    from_name: String::new(),
                    target_raw: None,
                    names,
                    count,
                    done: 0,
                    failed: 0,
                    files,
                    dirs,
                    links,
                    other,
                    hidden_by: DeedHiddenBy::None,
                    base_done_note: String::new(),
                    note: "Вернуть удалённое нельзя: корзины нет.".into(),
                    details,
                    pending_delete: Some(targets),
                    cancel_batch: None,
                    verify: None,
                });
                drop(desk);
                self.shared.tell(side);
                ok("")
            }
            _ => unreachable!(),
        }
    }

    pub fn files_text(&self, side: usize) -> Value {
        let desk = held(&self.shared.desk);
        preview_view(
            desk.panes.pane(SIDES[side]).preview(),
            desk.preview_error[side],
        )
    }

    pub fn carrier_take(&self, side: usize) -> Value {
        let skipped = {
            let mut desk = held(&self.shared.desk);
            let desk = &mut *desk;
            let pane = desk.panes.pane(SIDES[side]);
            let asked = pane.selected_names().len();
            match desk.carrier.load_from_pane(pane) {
                Ok(report) => {
                    desk.carrier_gen = desk.carrier_gen.wrapping_add(1);
                    asked - report.loaded_files
                }
                Err(_) => {
                    return json!({
                        "count": 0,
                        "skipped": asked,
                        "bytes": 0,
                        "address": "",
                        "user": "",
                        "host": "",
                        "path": "",
                        "profile": "",
                    });
                }
            }
        };
        let mut out = self.carrier();
        out["skipped"] = json!(skipped);
        out
    }

    pub fn carrier(&self) -> Value {
        let desk = held(&self.shared.desk);
        let ep = carrier_endpoint(&desk.carrier);
        json!({
            "count": desk.carrier.len(),
            "bytes": desk.carrier.total_bytes_checked().unwrap_or(0),
            "address": ep.as_ref().map_or("", |e| e.address.as_str()),
            "user": ep.as_ref().map_or("", |e| e.user.as_str()),
            "host": ep.as_ref().map_or("", |e| e.host.as_str()),
            "path": ep.as_ref().map_or("", |e| e.path.as_str()),
            "profile": desk.carrier.source().map_or_else(String::new, |s| place_id(s.profile.0)),
            "skipped": 0,
        })
    }

    pub fn carrier_clear(&self) {
        let mut desk = held(&self.shared.desk);
        desk.carrier.clear();
        desk.carrier_gen = desk.carrier_gen.wrapping_add(1);
    }

    pub fn plan(&self, side: usize) {
        let (number, carrier_gen) = {
            let mut desk = held(&self.shared.desk);
            let number = desk.number();
            let carrier_gen = desk.carrier_gen;
            let from = carrier_endpoint(&desk.carrier);
            let to = pane_endpoint(&desk, side);
            desk.plan = Some(Plan {
                side,
                number,
                carrier_gen,
                from,
                to,
                state: Planned::Asking,
            });
            (number, carrier_gen)
        };
        self.runtime
            .spawn(self.shared.clone().plan(side, number, carrier_gen));
    }

    pub fn plan_state(&self) -> Value {
        plan_view(held(&self.shared.desk).plan.as_ref())
    }

    pub fn plan_choose(&self, index: usize, choice: &str) -> bool {
        let mut desk = held(&self.shared.desk);
        let Some(plan_side) = desk.plan.as_ref().map(|p| p.side) else {
            return false;
        };
        // Сначала вычисляем проверку на занятость в панели назначения без удержания mutable-ссылки на plan.
        let (dest_profile, source_name, pane_taken_check): (u64, RawName, HashSet<RawName>) = {
            let Some(Plan {
                state: Planned::Ready { plan, .. },
                ..
            }) = desk.plan.as_ref()
            else {
                return false;
            };
            let Some(item) = plan.items().get(index) else {
                return false;
            };
            let dest_profile = plan.dest().profile.0;
            let source_name = item.source_name.clone();
            // Для автопереименования проверяем видимые/загруженные имена панели назначения.
            let mut taken_in_pane = HashSet::new();
            if choice == "rename" {
                let base = auto_rename_base(dest_profile, &source_name);
                if desk.dest_pane_has(plan_side, plan, &base) {
                    taken_in_pane.insert(base.clone());
                }
                for n in 2..1000 {
                    if let Some(cand) = numbered(&base, n)
                        && desk.dest_pane_has(plan_side, plan, &cand)
                    {
                        taken_in_pane.insert(cand);
                    }
                }
            }
            (dest_profile, source_name, taken_in_pane)
        };

        let Some(Plan {
            state:
                Planned::Ready {
                    plan,
                    taken,
                    notice,
                    ..
                },
            ..
        }) = &mut desk.plan
        else {
            return false;
        };

        let ok = match choice {
            "skip" => plan.resolve_skip(index).is_ok(),
            "keep" => {
                let free = !plan.dest().existing.contains_key(&source_name)
                    && !is_same_file_target(plan, index, &source_name)
                    && !sibling_uses_target(plan, index, &source_name)
                    && valid_on_dest(dest_profile, &source_name).is_ok();
                free && plan.resolve_rename(index, source_name).is_ok()
            }
            "rename" => {
                let base = auto_rename_base(dest_profile, &source_name);
                let occupied = |cand: &RawName| {
                    valid_on_dest(dest_profile, cand).is_err()
                        || plan.dest().existing.contains_key(cand)
                        || pane_taken_check.contains(cand)
                        || is_same_file_target(plan, index, cand)
                        || sibling_uses_target(plan, index, cand)
                };
                let chosen = if base != source_name && !occupied(&base) {
                    Some(base)
                } else {
                    free_name(&base, occupied)
                };
                chosen.is_some_and(|new| plan.resolve_rename(index, new).is_ok())
            }
            "replace" => {
                // Проверяем возможность замены ДО изменения плана, чтобы отказ не ломал текущее решение.
                let valid_target = !is_same_file_target(plan, index, &source_name)
                    && !sibling_uses_target(plan, index, &source_name);
                let version = if valid_target {
                    match plan.dest().existing.get(&source_name) {
                        Some(entry) if entry.kind.is_regular_file() => entry.version.clone(),
                        _ => None,
                    }
                } else {
                    None
                };
                match version {
                    Some(version) => {
                        if plan.items()[index].target_name != source_name
                            || plan.items()[index].is_skipped()
                        {
                            let _ = plan.resolve_rename(index, source_name);
                        }
                        plan.resolve_overwrite(index, version).is_ok()
                    }
                    None => false,
                }
            }
            _ => false,
        };
        if ok {
            if choice == "rename" && index < taken.len() {
                taken[index] = true;
            }
            if plan.unresolved_count() == 0 {
                *notice = None;
            }
            drop(desk);
            self.shared.tell(COPYING);
        }
        ok
    }

    /// Ручной выбор своего имени для копии в плане. Не меняет источник.
    pub fn plan_rename(&self, index: usize, new_name: &str) -> Value {
        let mut desk = held(&self.shared.desk);
        let Some(plan_side) = desk.plan.as_ref().map(|p| p.side) else {
            return json!({ "ok": false, "error": "План не открыт", "name": "" });
        };
        let (dest_profile, pane_exists) = {
            let Some(plan_wrap) = desk.plan.as_ref() else {
                return json!({ "ok": false, "error": "План не открыт", "name": "" });
            };
            match &plan_wrap.state {
                Planned::Checking { .. } => {
                    return json!({
                        "ok": false,
                        "error": "Идёт проверка папки назначения — подождите",
                        "name": "",
                    });
                }
                Planned::Ready { plan, .. } => {
                    if index >= plan.items().len() {
                        return json!({ "ok": false, "error": "Файл не найден в плане", "name": "" });
                    }
                    let dest_profile = plan.dest().profile.0;
                    let candidate = match validate_manual_name(dest_profile, new_name) {
                        Ok(cand) => cand,
                        Err(err) => return json!({ "ok": false, "error": err, "name": "" }),
                    };
                    let pane_has = desk.dest_pane_has(plan_side, plan, &candidate);
                    (dest_profile, Some((candidate, pane_has)))
                }
                _ => return json!({ "ok": false, "error": "План не готов", "name": "" }),
            }
        };

        let Some((candidate, pane_has)) = pane_exists else {
            return json!({ "ok": false, "error": "План не готов", "name": "" });
        };
        let Some(Plan {
            state:
                Planned::Ready {
                    plan,
                    taken,
                    notice,
                    ..
                },
            ..
        }) = &mut desk.plan
        else {
            return json!({ "ok": false, "error": "План не готов", "name": "" });
        };

        if let Err(err) = valid_on_dest(dest_profile, &candidate) {
            return json!({ "ok": false, "error": err, "name": "" });
        }
        if is_same_file_target(plan, index, &candidate) {
            return json!({
                "ok": false,
                "error": "Это имя совпадает с исходным файлом — укажите другое имя",
                "name": "",
            });
        }
        if sibling_uses_target(plan, index, &candidate) {
            return json!({
                "ok": false,
                "error": "Это имя уже выбрано для другого файла в этой копии",
                "name": "",
            });
        }
        if let Some(existing) = plan.dest().existing.get(&candidate) {
            let msg = if existing.kind.is_regular_file() {
                "Файл с таким именем уже есть в папке назначения"
            } else {
                "В папке назначения это имя занято папкой или ссылкой"
            };
            return json!({ "ok": false, "error": msg, "name": "" });
        }
        if pane_has {
            return json!({
                "ok": false,
                "error": "В папке назначения уже есть запись с таким именем",
                "name": "",
            });
        }

        if plan.resolve_rename(index, candidate.clone()).is_err()
            || !plan.items()[index].is_resolved()
        {
            return json!({
                "ok": false,
                "error": "Не удалось назначить это имя — выберите другое",
                "name": "",
            });
        }
        if index < taken.len() {
            taken[index] = true;
        }
        if plan.unresolved_count() == 0 {
            *notice = None;
        }
        let display = candidate.display_text();
        drop(desk);
        self.shared.tell(COPYING);
        json!({ "ok": true, "error": "", "name": display })
    }

    pub fn plan_drop(&self) {
        held(&self.shared.desk).plan = None;
    }

    /// Запускает асинхронную проверку актуальности назначения вне потока кадра,
    /// затем (если условия не изменились) начинает копирование. Повторный вызов во время проверки отклоняется.
    pub fn plan_start(&self) -> bool {
        let precheck = {
            let mut desk = held(&self.shared.desk);
            let Some(plan_wrap) = desk.plan.as_ref() else {
                return false;
            };
            let (side, plan_number, carrier_gen) =
                (plan_wrap.side, plan_wrap.number, plan_wrap.carrier_gen);
            let Planned::Ready {
                plan, dest_asked, ..
            } = &plan_wrap.state
            else {
                return false;
            };
            if !plan.is_ready_to_start() || plan.active_item_count() == 0 {
                return false;
            }
            let src_att = plan.source().attempt;
            let dst_att = plan.dest().attempt;
            let dst_root = plan.dest().root.clone();
            let dst_dir = plan.dest().dir.clone();
            let dest_asked = *dest_asked;
            if desk.carrier_gen != carrier_gen || desk.carrier.len() != plan.items().len() {
                if let Some(p) = &mut desk.plan {
                    p.state =
                        Planned::Refused("Содержимое флешки изменилось — откройте план заново");
                }
                drop(desk);
                self.shared.tell(COPYING);
                return false;
            }
            if let Err(reason) =
                desk.verify_dest_pane_matches(side, dst_att, &dst_root, &dst_dir, dest_asked)
            {
                if let Some(p) = &mut desk.plan {
                    p.state = Planned::Refused(reason);
                }
                drop(desk);
                self.shared.tell(COPYING);
                return false;
            }
            (plan_number, src_att, dst_att)
        };

        let (plan_number, source_attempt, dest_attempt) = precheck;
        if let Err(reason) = self
            .shared
            .check_endpoints_alive(source_attempt, dest_attempt)
        {
            let mut desk = held(&self.shared.desk);
            if let Some(p) = &mut desk.plan
                && p.number == plan_number
            {
                p.state = Planned::Refused(reason);
            }
            drop(desk);
            self.shared.tell(COPYING);
            return false;
        }

        let spawned_args = {
            let mut desk = held(&self.shared.desk);
            let check_number = desk.number();
            let Some(mut plan_wrap) = desk.plan.take() else {
                return false;
            };
            if plan_wrap.number != plan_number {
                desk.plan = Some(plan_wrap);
                return false;
            }
            let Planned::Ready {
                plan,
                taken,
                dest_asked,
                source,
                dest,
                ..
            } = plan_wrap.state
            else {
                desk.plan = Some(plan_wrap);
                return false;
            };
            if !plan.is_ready_to_start() || plan.active_item_count() == 0 {
                plan_wrap.state = Planned::Ready {
                    plan,
                    taken,
                    dest_asked,
                    notice: None,
                    source,
                    dest,
                };
                desk.plan = Some(plan_wrap);
                return false;
            }
            let side = plan_wrap.side;
            let carrier_gen = plan_wrap.carrier_gen;
            let dest_project = plan.dest().project.clone();
            let dest_root = plan.dest().root.clone();
            let dest_dir = plan.dest().dir.clone();
            let dest_labels = plan.dest().labels.clone();
            let mut unique_names = BTreeSet::new();
            for item in plan.items() {
                unique_names.insert(item.source_name.clone());
                unique_names.insert(item.target_name.clone());
            }
            let names_to_check: Vec<RawName> = unique_names.into_iter().collect();
            let dest_store = dest.clone();
            plan_wrap.state = Planned::Checking {
                check_number,
                plan,
                taken,
                dest_asked,
                source,
                dest,
            };
            desk.plan = Some(plan_wrap);
            (
                check_number,
                side,
                carrier_gen,
                dest_asked,
                dest_store,
                dest_project,
                dest_root,
                dest_dir,
                dest_labels,
                names_to_check,
            )
        };

        let (
            check_number,
            side,
            carrier_gen,
            dest_asked,
            dest_store,
            dest_project,
            dest_root,
            dest_dir,
            dest_labels,
            names_to_check,
        ) = spawned_args;

        self.shared.tell(COPYING);
        self.runtime.spawn(self.shared.clone().verify_and_start(
            plan_number,
            check_number,
            side,
            carrier_gen,
            dest_asked,
            dest_store,
            dest_project,
            dest_root,
            dest_dir,
            dest_labels,
            names_to_check,
            source_attempt,
            dest_attempt,
        ));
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

    /// action: go, pause, cancel, drop, reconcile. Убрать из списка можно только законченное или отменённое.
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
                    .filter_map(|job| TransferJobKey::of(job, &copy.queue))
                    .collect();
                for job in &jobs {
                    go_on(&mut copy.queue, job);
                }
            }
            "reconcile" => {
                let jobs: Vec<_> = copy
                    .queue
                    .jobs()
                    .iter()
                    .filter(|job| matches!(job.status, JobStatus::Uncertain { .. }))
                    .filter_map(|job| TransferJobKey::of(job, &copy.queue))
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
        copy.busy =
            copy.busy || copy.queue.pending_command_count() > 0 || copy.queue.active_count() > 0;
        copy.wake.notify_one();
        drop(desk);
        self.shared.tell(COPYING);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn wait_until(timeout_ms: u64, mut cond: impl FnMut() -> bool) {
        let start = std::time::Instant::now();
        while start.elapsed().as_millis() < u128::from(timeout_ms) {
            if cond() {
                return;
            }
            std::thread::sleep(std::time::Duration::from_millis(5));
        }
        panic!("condition timed out after {timeout_ms} ms");
    }

    fn open_local(engine: &Engine, side: usize, dir: &std::path::Path, expect: &str) {
        engine.files_open(side, HERE, dir.to_str().unwrap().to_owned());
        wait_until(5_000, || engine.files_view(side, 0, 50)["status"] == expect);
    }

    #[test]
    fn back_from_cached_directory_reports_success_and_notifies_the_pane() {
        let engine = Engine::new(env!("CARGO_PKG_VERSION")).unwrap();
        let dir = tempfile::tempdir().unwrap();
        std::fs::create_dir(dir.path().join("child")).unwrap();
        open_local(&engine, 0, dir.path(), "ready");
        let view = engine.files_view(0, 0, 5);
        let key = view["rows"][0]["key"].as_str().unwrap().to_owned();
        assert!(engine.files_go(0, "enter", &key));
        wait_until(5_000, || engine.files_view(0, 0, 5)["status"] == "empty");
        assert!(engine.files_view(0, 0, 5)["can_back"].as_bool().unwrap());
        engine.poll(100);
        assert!(engine.files_go(0, "back", ""));
        assert_eq!(engine.files_view(0, 0, 5)["rows"][0]["key"], key);
        assert!(
            engine
                .poll(100)
                .iter()
                .any(|event| matches!(event, crate::engine::Event::Files { side: 0 }))
        );
        assert!(!engine.files_go(0, "back", ""));
    }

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

    fn row_index_by_display(view: &Value, exact_display: &str) -> usize {
        view["rows"]
            .as_array()
            .unwrap()
            .iter()
            .position(|row| row["display_name"].as_str() == Some(exact_display))
            .unwrap_or_else(|| panic!("row '{exact_display}' not found in {view}"))
    }

    fn build_plan_from_all(engine: &Engine, src_side: usize, dst_side: usize) -> Value {
        engine.files_pick(src_side, 0, "all");
        let taken = engine.carrier_take(src_side);
        assert!(
            taken["count"].as_u64().unwrap_or(0) > 0,
            "carrier empty: {taken}"
        );
        engine.plan(dst_side);
        wait_until(5_000, || engine.plan_state()["state"] != "asking");
        engine.plan_state()
    }

    #[test]
    fn revalidation_blocks_start_when_file_appears_on_destination_and_returns_to_choice() {
        let engine = Engine::new(env!("CARGO_PKG_VERSION")).unwrap();
        let src = tempfile::tempdir().unwrap();
        let dst = tempfile::tempdir().unwrap();
        std::fs::write(src.path().join("new.txt"), b"from-src").unwrap();

        open_local(&engine, 0, src.path(), "ready");
        open_local(&engine, 1, dst.path(), "empty");

        let plan = build_plan_from_all(&engine, 0, 1);
        assert_eq!(plan["state"], "ready");
        assert_eq!(plan["ready"], true);
        assert!(!plan["from"]["path"].as_str().unwrap().is_empty());
        assert!(!plan["to"]["path"].as_str().unwrap().is_empty());
        assert_eq!(plan["from"]["user"], LOCAL_USER);
        assert_eq!(plan["to"]["host"], LOCAL_HOST);

        // Внешний процесс создаёт файл с тем же именем в папке назначения до нажатия Enter.
        std::fs::write(dst.path().join("new.txt"), b"external-keep").unwrap();

        assert!(engine.plan_start());
        wait_until(5_000, || engine.plan_state()["state"] != "checking");

        let after = engine.plan_state();
        assert_eq!(after["state"], "ready");
        assert_eq!(after["ready"], false);
        assert_eq!(after["items"][0]["stale"], true);
        assert_eq!(after["items"][0]["taken"], true);
        assert!(!after["notice"].as_str().unwrap().is_empty());
        assert!(engine.transfers().as_array().unwrap().is_empty());
        assert_eq!(
            std::fs::read(dst.path().join("new.txt")).unwrap(),
            b"external-keep"
        );

        // Пользователь вводит своё имя для копии и запускает снова.
        let ren = engine.plan_rename(0, "копия_нового.txt");
        assert_eq!(ren["ok"], true, "{ren}");
        assert_eq!(engine.plan_state()["ready"], true);
        assert!(engine.plan_start());
        wait_until(5_000, || engine.plan_state()["state"] == "started");
        wait_until(5_000, || {
            let list = engine.transfers();
            let arr = list.as_array().unwrap();
            arr.len() == 1 && arr[0]["ready"] == 1 && arr[0]["busy"] == false
        });
        assert_eq!(
            std::fs::read(dst.path().join("new.txt")).unwrap(),
            b"external-keep"
        );
        assert_eq!(
            std::fs::read(dst.path().join("копия_нового.txt")).unwrap(),
            b"from-src"
        );
        assert_eq!(
            std::fs::read(src.path().join("new.txt")).unwrap(),
            b"from-src"
        );
    }

    #[test]
    fn revalidation_clears_stale_overwrite_approval_when_dest_changes_or_vanishes() {
        let engine = Engine::new(env!("CARGO_PKG_VERSION")).unwrap();
        let src = tempfile::tempdir().unwrap();
        let dst = tempfile::tempdir().unwrap();
        std::fs::write(src.path().join("shared.txt"), b"new-source-data").unwrap();
        std::fs::write(dst.path().join("shared.txt"), b"v1").unwrap();

        open_local(&engine, 0, src.path(), "ready");
        open_local(&engine, 1, dst.path(), "ready");

        let plan = build_plan_from_all(&engine, 0, 1);
        assert_eq!(plan["items"][0]["taken"], true);
        assert_eq!(plan["items"][0]["can_replace"], true);
        assert!(engine.plan_choose(0, "replace"));
        assert_eq!(engine.plan_state()["ready"], true);

        // Версия файла в назначении изменилась после согласия на замену.
        std::fs::write(dst.path().join("shared.txt"), b"v2-modified-externally").unwrap();
        assert!(engine.plan_start());
        wait_until(5_000, || engine.plan_state()["state"] != "checking");

        let after = engine.plan_state();
        assert_eq!(after["state"], "ready");
        assert_eq!(after["ready"], false);
        assert_eq!(after["items"][0]["stale"], true);
        assert_eq!(after["items"][0]["choice"], "");
        assert!(engine.transfers().as_array().unwrap().is_empty());
        assert_eq!(
            std::fs::read(dst.path().join("shared.txt")).unwrap(),
            b"v2-modified-externally"
        );

        // Файл в назначении исчез после повторного согласия на замену: прежнее согласие снимается.
        assert!(engine.plan_choose(0, "replace"));
        std::fs::remove_file(dst.path().join("shared.txt")).unwrap();
        assert!(engine.plan_start());
        wait_until(5_000, || engine.plan_state()["state"] != "checking");

        let vanished = engine.plan_state();
        assert_eq!(vanished["state"], "ready");
        assert_eq!(vanished["ready"], false);
        assert_eq!(vanished["items"][0]["stale"], true);
        assert_eq!(vanished["items"][0]["can_replace"], false);
        assert_eq!(vanished["items"][0]["can_keep"], true);
        // Ошибочный вызов replace не должен снимать stale!
        assert!(!engine.plan_choose(0, "replace"));
        assert_eq!(engine.plan_state()["ready"], false);
        assert_eq!(engine.plan_state()["items"][0]["stale"], true);

        // Явное подтверждение «keep» позволяет скопировать под исходным именем.
        assert!(engine.plan_choose(0, "keep"));
        assert_eq!(engine.plan_state()["ready"], true);
        assert!(engine.plan_start());
        wait_until(5_000, || engine.plan_state()["state"] == "started");
        wait_until(5_000, || {
            let list = engine.transfers();
            let arr = list.as_array().unwrap();
            arr.len() == 1 && arr[0]["ready"] == 1 && arr[0]["busy"] == false
        });
        assert_eq!(
            std::fs::read(dst.path().join("shared.txt")).unwrap(),
            b"new-source-data"
        );
    }

    #[test]
    fn revalidation_catches_occupied_custom_rename_target_and_kind_change() {
        let engine = Engine::new(env!("CARGO_PKG_VERSION")).unwrap();
        let src = tempfile::tempdir().unwrap();
        let dst = tempfile::tempdir().unwrap();
        std::fs::write(src.path().join("shared.txt"), b"payload").unwrap();
        std::fs::write(dst.path().join("shared.txt"), b"old").unwrap();

        open_local(&engine, 0, src.path(), "ready");
        open_local(&engine, 1, dst.path(), "ready");

        build_plan_from_all(&engine, 0, 1);
        assert_eq!(engine.plan_rename(0, "picked.txt")["ok"], true);
        // Перед стартом кто-то создал каталог с выбранным новым именем.
        std::fs::create_dir(dst.path().join("picked.txt")).unwrap();

        assert!(engine.plan_start());
        wait_until(5_000, || engine.plan_state()["state"] != "checking");
        let after = engine.plan_state();
        assert_eq!(after["state"], "ready");
        assert_eq!(after["ready"], false);
        assert_eq!(after["items"][0]["stale"], true);
        assert_eq!(after["items"][0]["conflict"], "blocked");
        assert!(engine.transfers().as_array().unwrap().is_empty());
    }

    #[test]
    fn revalidation_handles_double_enter_esc_panel_switch_and_disconnect_during_check() {
        let engine = Engine::new(env!("CARGO_PKG_VERSION")).unwrap();
        let src = tempfile::tempdir().unwrap();
        let dst = tempfile::tempdir().unwrap();
        let other_dst = tempfile::tempdir().unwrap();
        std::fs::write(src.path().join("a.txt"), b"hello").unwrap();

        open_local(&engine, 0, src.path(), "ready");
        open_local(&engine, 1, dst.path(), "empty");

        // 1. Повторный Enter и отмена (Esc / plan_drop) во время асинхронной проверки.
        build_plan_from_all(&engine, 0, 1);
        let entered = Arc::new(Notify::new());
        let release = Arc::new(Notify::new());
        held(&engine.shared.desk).recheck_gate = Some((entered.clone(), release.clone()));

        assert!(engine.plan_start());
        engine.runtime.block_on(entered.notified());
        assert_eq!(engine.plan_state()["state"], "checking");
        assert_eq!(engine.plan_state()["checking"], true);
        // Повторный Enter и правки во время проверки отклоняются.
        assert!(!engine.plan_start());
        assert!(!engine.plan_choose(0, "skip"));
        assert_eq!(engine.plan_rename(0, "other.txt")["ok"], false);

        // Esc отменяет план, пока проверка идёт: после выхода проверки копирование не начинается.
        engine.plan_drop();
        release.notify_one();
        std::thread::sleep(std::time::Duration::from_millis(60));
        assert!(engine.transfers().as_array().unwrap().is_empty());

        // 2. Смена каталога в панели назначения во время проверки.
        build_plan_from_all(&engine, 0, 1);
        let entered = Arc::new(Notify::new());
        let release = Arc::new(Notify::new());
        held(&engine.shared.desk).recheck_gate = Some((entered.clone(), release.clone()));

        assert!(engine.plan_start());
        engine.runtime.block_on(entered.notified());
        open_local(&engine, 1, other_dst.path(), "empty");
        release.notify_one();
        wait_until(5_000, || engine.plan_state()["state"] == "refused");
        assert!(engine.transfers().as_array().unwrap().is_empty());
        engine.plan_drop();

        // 2б. Смена профиля (переход на другой сервер) в панели назначения во время проверки.
        open_local(&engine, 1, dst.path(), "empty");
        build_plan_from_all(&engine, 0, 1);
        let entered = Arc::new(Notify::new());
        let release = Arc::new(Notify::new());
        held(&engine.shared.desk).recheck_gate = Some((entered.clone(), release.clone()));

        assert!(engine.plan_start());
        engine.runtime.block_on(entered.notified());
        // Переключаем правую панель на другой профиль (42); даже если открытие не удалось,
        // план обязан отказать и не запускать копирование в прежнюю папку.
        engine.files_open(1, 42, "/tmp".to_owned());
        wait_until(5_000, || engine.files_view(1, 0, 5)["status"] == "error");
        release.notify_one();
        wait_until(5_000, || engine.plan_state()["state"] == "refused");
        assert!(engine.transfers().as_array().unwrap().is_empty());
        engine.plan_drop();

        // 3. Обрыв соединения (lose) во время проверки.
        open_local(&engine, 1, dst.path(), "empty");
        build_plan_from_all(&engine, 0, 1);
        let entered = Arc::new(Notify::new());
        let release = Arc::new(Notify::new());
        held(&engine.shared.desk).recheck_gate = Some((entered.clone(), release.clone()));

        assert!(engine.plan_start());
        engine.runtime.block_on(entered.notified());
        held(&engine.shared.desk).lose(AttemptId::new(ProfileId(HERE), 1));
        assert_eq!(engine.plan_state()["state"], "refused");
        release.notify_one();
        std::thread::sleep(std::time::Duration::from_millis(60));
        assert!(engine.transfers().as_array().unwrap().is_empty());

        // 4. Обычный запуск без гонки стартует ровно один раз, повторный Enter после Started отклонён.
        held(&engine.shared.desk).recheck_gate = None;
        open_local(&engine, 1, dst.path(), "empty");
        build_plan_from_all(&engine, 0, 1);
        assert!(engine.plan_start());
        wait_until(5_000, || engine.plan_state()["state"] == "started");
        assert!(!engine.plan_start());
        wait_until(5_000, || {
            let list = engine.transfers();
            let arr = list.as_array().unwrap();
            arr.len() == 1 && arr[0]["ready"] == 1 && arr[0]["busy"] == false
        });
        assert_eq!(engine.transfers().as_array().unwrap().len(), 1);
    }

    #[test]
    fn manual_rename_validates_component_collisions_cyrillic_and_keeps_source() {
        let engine = Engine::new(env!("CARGO_PKG_VERSION")).unwrap();
        let src = tempfile::tempdir().unwrap();
        let dst = tempfile::tempdir().unwrap();
        std::fs::write(src.path().join("a.txt"), b"AAA").unwrap();
        std::fs::write(src.path().join("b.txt"), b"BBB").unwrap();
        std::fs::write(dst.path().join("a.txt"), b"OLD-A").unwrap();
        std::fs::write(dst.path().join("already.txt"), b"OCCUPIED").unwrap();

        open_local(&engine, 0, src.path(), "ready");
        open_local(&engine, 1, dst.path(), "ready");

        let plan = build_plan_from_all(&engine, 0, 1);
        let idx_a = plan["items"]
            .as_array()
            .unwrap()
            .iter()
            .position(|i| i["name"] == "a.txt")
            .unwrap();

        for bad in ["", ".", "..", "sub/file.txt", "line1\nline2", "tab\tname"] {
            let res = engine.plan_rename(idx_a, bad);
            assert_eq!(res["ok"], false, "should reject {bad:?}: {res}");
            assert!(!res["error"].as_str().unwrap().is_empty());
        }
        if cfg!(windows) {
            for bad in [
                "sub\\file.txt",
                "CON",
                "NUL.txt",
                "bad:name.txt",
                "dot.",
                "sp ",
            ] {
                let res = engine.plan_rename(idx_a, bad);
                assert_eq!(res["ok"], false, "should reject Windows {bad:?}: {res}");
            }
        }
        // Коллизия с другим файлом внутри выделения (b.txt).
        assert_eq!(engine.plan_rename(idx_a, "b.txt")["ok"], false);
        // Занятое имя, которого не было в исходном списке флешки, но оно есть в панели назначения.
        assert_eq!(engine.plan_rename(idx_a, "already.txt")["ok"], false);
        // Занятое имя из плана.
        assert_eq!(engine.plan_rename(idx_a, "a.txt")["ok"], false);

        // Валидное кириллическое имя уведомляет клиент событием COPYING.
        engine.poll(100);
        let ok = engine.plan_rename(idx_a, "отчёт_копия_2026.txt");
        assert_eq!(ok["ok"], true, "{ok}");
        assert!(
            engine
                .poll(100)
                .iter()
                .any(|e| matches!(e, crate::engine::Event::Files { side: -1 }))
        );
        assert_eq!(engine.plan_state()["items"][idx_a]["name"], "a.txt");
        assert_eq!(
            engine.plan_state()["items"][idx_a]["new_name"],
            "отчёт_копия_2026.txt"
        );
        assert_eq!(engine.plan_state()["ready"], true);

        // Копирование в ту же папку: совпадение с исходником запрещено.
        engine.plan_drop();
        open_local(&engine, 1, src.path(), "ready");
        let same = build_plan_from_all(&engine, 0, 1);
        assert_eq!(same["items"][0]["conflict"], "same");
        assert_eq!(same["items"][0]["can_replace"], false);
        assert_eq!(
            engine.plan_rename(0, same["items"][0]["name"].as_str().unwrap())["ok"],
            false
        );
        // Автопереименование для Linux-имени с недопустимыми на Windows символами даёт валидное имя.
        if cfg!(windows) {
            let weird = RawName::from_bytes(b"bad:name?\xff.txt".to_vec()).unwrap();
            let safe = auto_rename_base(HERE, &weird);
            assert!(valid_on_dest(HERE, &safe).is_ok(), "{safe:?}");
        }
    }

    #[test]
    fn auto_rename_skips_occupied_pane_entries_and_failed_replace_preserves_choice() {
        let engine = Engine::new(env!("CARGO_PKG_VERSION")).unwrap();
        let src = tempfile::tempdir().unwrap();
        let dst = tempfile::tempdir().unwrap();
        std::fs::write(src.path().join("shared.txt"), b"from-a").unwrap();
        std::fs::write(src.path().join("dir_clash"), b"file-a").unwrap();
        std::fs::write(dst.path().join("shared.txt"), b"old-1").unwrap();
        std::fs::write(dst.path().join("shared (2).txt"), b"old-2").unwrap();
        std::fs::create_dir(dst.path().join("dir_clash")).unwrap();

        open_local(&engine, 0, src.path(), "ready");
        open_local(&engine, 1, dst.path(), "ready");

        let plan = build_plan_from_all(&engine, 0, 1);
        let idx_shared = plan["items"]
            .as_array()
            .unwrap()
            .iter()
            .position(|i| i["name"] == "shared.txt")
            .unwrap();
        let idx_dir = plan["items"]
            .as_array()
            .unwrap()
            .iter()
            .position(|i| i["name"] == "dir_clash")
            .unwrap();

        // Автопереименование пропускает уже существующий в панели «shared (2).txt».
        assert!(engine.plan_choose(idx_shared, "rename"));
        assert_eq!(
            engine.plan_state()["items"][idx_shared]["new_name"],
            "shared (3).txt"
        );

        // Для конфликта с папкой replace возвращает false и НЕ портит ранее выбранный rename.
        assert!(engine.plan_choose(idx_dir, "rename"));
        assert_eq!(engine.plan_state()["ready"], true);
        assert!(!engine.plan_choose(idx_dir, "replace"));
        let still = engine.plan_state();
        assert_eq!(still["ready"], true);
        assert_eq!(still["items"][idx_dir]["choice"], "rename");
    }

    #[test]
    fn ambiguous_names_and_preview_errors_are_reported_clearly() {
        let engine = Engine::new(env!("CARGO_PKG_VERSION")).unwrap();
        let dir = tempfile::tempdir().unwrap();
        std::fs::create_dir(dir.path().join("subdir")).unwrap();
        std::fs::write(dir.path().join("report.txt"), b"latin").unwrap();
        std::fs::write(dir.path().join("r\u{0435}p\u{043e}rt.txt"), b"cyrillic").unwrap();
        std::fs::write(dir.path().join("empty.txt"), b"").unwrap();
        std::fs::write(dir.path().join("bin.dat"), [0u8, 1, 2, 255, 0, 9]).unwrap();

        open_local(&engine, 0, dir.path(), "ready");
        let view = engine.files_view(0, 0, 50);
        let i_lat = row_index_by_display(&view, "report.txt");
        let i_cyr = row_index_by_display(&view, "r\u{0435}p\u{043e}rt.txt");
        assert_eq!(view["rows"][i_lat]["visually_ambiguous"], true);
        assert_eq!(view["rows"][i_cyr]["visually_ambiguous"], true);
        assert_ne!(view["rows"][i_lat]["key"], view["rows"][i_cyr]["key"]);
        assert!(!view["rows"][i_lat]["tag"].as_str().unwrap().is_empty());
        assert!(
            !view["rows"][i_cyr]["name_hint"]
                .as_str()
                .unwrap()
                .is_empty()
        );

        // Предпросмотр по hex-ключу различает двойников.
        let key_cyr = view["rows"][i_cyr]["key"].as_str().unwrap();
        engine.files_preview(0, key_cyr);
        wait_until(5_000, || engine.files_text(0)["state"] == "ready");
        assert_eq!(engine.files_text(0)["text"], "cyrillic");

        // Пустой файл помечается empty=true.
        let key_empty = view["rows"][row_index_by_display(&view, "empty.txt")]["key"]
            .as_str()
            .unwrap();
        engine.files_preview(0, key_empty);
        wait_until(5_000, || engine.files_text(0)["state"] == "ready");
        assert_eq!(engine.files_text(0)["empty"], true);
        assert_eq!(engine.files_text(0)["size"], 0);

        // Бинарный файл содержит размер и hex-образец.
        let key_bin = view["rows"][row_index_by_display(&view, "bin.dat")]["key"]
            .as_str()
            .unwrap();
        engine.files_preview(0, key_bin);
        wait_until(5_000, || engine.files_text(0)["state"] == "binary");
        assert_eq!(engine.files_text(0)["size"], 6);
        assert!(!engine.files_text(0)["hex"].as_str().unwrap().is_empty());

        // Попытка предпросмотра каталога отдаёт ошибку и уведомляет панель.
        engine.poll(100);
        let key_dir = view["rows"][row_index_by_display(&view, "subdir")]["key"]
            .as_str()
            .unwrap();
        engine.files_preview(0, key_dir);
        let txt = engine.files_text(0);
        assert_eq!(txt["state"], "error");
        assert!(!txt["error"].as_str().unwrap().is_empty());
        assert!(
            engine
                .poll(100)
                .iter()
                .any(|e| matches!(e, crate::engine::Event::Files { side: 0 }))
        );
    }

    #[test]
    fn uncertain_commit_is_reported_separately_and_never_auto_retries_or_cancels_blindly() {
        use rootrunner_files::{
            AdapterCommand, AdapterEvent, AdapterEventKind, ContentDigest, DestinationContext,
            FileVersion, ReconcileReport,
        };

        let engine = Engine::new(env!("CARGO_PKG_VERSION")).unwrap();
        let src_att = AttemptId::new(ProfileId(1), 1);
        let dst_att = AttemptId::new(ProfileId(2), 1);
        let root_a = RootId::new("/").unwrap();
        let root_b = RootId::new("/").unwrap();
        let mut carrier = VirtualCarrier::new(CarrierId(1), CarrierLimits::default()).unwrap();
        let name = RawName::from_str_checked("crit.bin").unwrap();
        carrier
            .load_explicit(
                CarrierSource {
                    profile: ProfileId(1),
                    attempt: src_att,
                    project: project(),
                    root: root_a.clone(),
                    labels: EndpointLabels::new("ops@srv-a:22", "ops", "", "/"),
                },
                vec![
                    rootrunner_files::CarrierItem::new(
                        RelPath::parse_relative("crit.bin").unwrap(),
                        FileVersion::new(4, Some(100)),
                    )
                    .unwrap(),
                ],
            )
            .unwrap();
        let dest = DestinationContext::new(
            dst_att,
            project(),
            root_b.clone(),
            RelPath::root(),
            EndpointLabels::new("deploy@srv-b:22", "deploy", "", "/"),
            Some(1024),
            Default::default(),
        );
        let plan = TransferPlan::build(&carrier, dest).unwrap();
        let mut queue = TransferQueue::from_plan(
            TransferId(77),
            CarrierId(1),
            &plan,
            TransferLimits::default(),
        )
        .unwrap();
        queue.start();

        // Проходим до выдачи CommitTempToFinal и теряем ответ сервера.
        let digest = ContentDigest::sha256([7u8; 32]);
        let prep = queue.pop_command().unwrap();
        let job_id = prep.job_id();
        queue.apply_event(AdapterEvent {
            op: prep.op(),
            job_id,
            source_attempt: None,
            dest_attempt: Some(dst_att),
            kind: AdapterEventKind::TempPrepared {
                confirmed_offset: 0,
                resume_supported: true,
            },
        });
        let chunk = queue.pop_command().unwrap();
        queue.apply_event(AdapterEvent {
            op: chunk.op(),
            job_id,
            source_attempt: Some(src_att),
            dest_attempt: Some(dst_att),
            kind: AdapterEventKind::ChunkTransferred {
                offset: 0,
                bytes_written: 4,
                partial_digest: Some(digest.clone()),
            },
        });
        let verify = queue.pop_command().unwrap();
        queue.apply_event(AdapterEvent {
            op: verify.op(),
            job_id,
            source_attempt: Some(src_att),
            dest_attempt: Some(dst_att),
            kind: AdapterEventKind::VerifiedBeforeCommit {
                current_source_version: FileVersion::new(4, Some(100)),
                source_digest: digest.clone(),
                temp_size: 4,
                temp_digest: digest.clone(),
            },
        });
        let commit = queue.pop_command().unwrap();
        assert!(matches!(commit, AdapterCommand::CommitTempToFinal { .. }));
        queue.apply_event(AdapterEvent {
            op: commit.op(),
            job_id,
            source_attempt: None,
            dest_attempt: Some(dst_att),
            kind: AdapterEventKind::CommitResponseLost,
        });

        let dummy = Store::local(AttemptId::new(ProfileId(HERE), 1));
        held(&engine.shared.desk).copies.push(Copy {
            id: 77,
            queue,
            courier: Arc::new(Courier::new(dummy.clone(), dummy)),
            wake: Arc::new(Notify::new()),
            source: 1,
            dest: 2,
            gone: false,
            busy: false,
        });

        let view = &engine.transfers()[0];
        assert_eq!(view["uncertain"], 1);
        assert_eq!(view["stuck"], 1);
        assert_eq!(view["can_cancel"], false);
        assert_eq!(view["files"][0]["state"], "unsure");
        assert_eq!(view["files"][0]["action"], "reconcile");
        assert_eq!(view["files"][0]["can_cancel"], false);

        // Отмена до сверки отклоняется; повторная запись сама не запускается.
        engine.transfer_do(77, "cancel");
        assert_eq!(engine.transfers()[0]["uncertain"], 1);
        assert_eq!(
            held(&engine.shared.desk).copies[0]
                .queue
                .pending_command_count(),
            0
        );

        // Переподключение не запускает запись автоматически.
        let dst_att2 = AttemptId::new(ProfileId(2), 2);
        held(&engine.shared.desk).copies[0]
            .queue
            .rebind_dest_attempt(dst_att2)
            .unwrap();
        assert_eq!(
            held(&engine.shared.desk).copies[0]
                .queue
                .pending_command_count(),
            0
        );
        assert_eq!(engine.transfers()[0]["uncertain"], 1);

        // Явный F8 («go») запускает ТОЛЬКО сверку ReconcileFinal, не коммит!
        engine.transfer_do(77, "go");
        let rec_cmd = held(&engine.shared.desk).copies[0]
            .queue
            .pop_command()
            .expect("reconcile command expected");
        assert!(matches!(rec_cmd, AdapterCommand::ReconcileFinal { .. }));

        // Сверка сообщает, что временный файл цел, а назначение не тронуто.
        held(&engine.shared.desk).copies[0]
            .queue
            .apply_event(AdapterEvent {
                op: rec_cmd.op(),
                job_id,
                source_attempt: None,
                dest_attempt: Some(dst_att2),
                kind: AdapterEventKind::ReconcileReported(
                    ReconcileReport::TempIntactFinalUntouched {
                        temp_size: 4,
                        temp_digest: digest,
                    },
                ),
            });
        let awaiting = &engine.transfers()[0];
        assert_eq!(awaiting["uncertain"], 1);
        assert_eq!(awaiting["files"][0]["action"], "confirm_commit");
        assert_eq!(awaiting["files"][0]["can_cancel"], true);

        // Только после второго явного F8 выдаётся CommitTempToFinal.
        engine.transfer_do(77, "go");
        let retry_cmd = held(&engine.shared.desk).copies[0]
            .queue
            .pop_command()
            .expect("commit retry expected");
        assert!(matches!(
            retry_cmd,
            AdapterCommand::CommitTempToFinal { .. }
        ));
        let _ = name;
    }

    #[test]
    fn files_do_mkdir_touch_rename_remove_cursor_hidden_and_filter() {
        let engine = Engine::new(env!("CARGO_PKG_VERSION")).unwrap();
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("a.txt"), b"alpha").unwrap();
        std::fs::write(dir.path().join("b.txt"), b"beta").unwrap();
        std::fs::write(dir.path().join("c.txt"), b"gamma").unwrap();

        open_local(&engine, 0, dir.path(), "ready");

        // 1. Validation rejects bad names BEFORE sending.
        for bad in ["", ".", "..", "a/b", "a\0b", "a\nb", "a\u{202E}txt"] {
            let res = engine.files_do(0, "mkdir", "", bad);
            assert_eq!(res["ok"], false, "should reject {bad:?}: {res}");
            assert!(!res["note"].as_str().unwrap().is_empty());
        }
        if cfg!(windows) {
            for bad in ["CON", "nul.txt", "a:b", "dot.", "sp ", "a\\b"] {
                let res = engine.files_do(0, "touch", "", bad);
                assert_eq!(res["ok"], false, "should reject Windows {bad:?}: {res}");
            }
        }

        // 2. mkdir creates directory, refreshes list, and places cursor on created dir.
        let r = engine.files_do(0, "mkdir", "", "новая папка");
        assert_eq!(r["ok"], true, "{r}");
        wait_until(5_000, || {
            let v = engine.files_view(0, 0, 50);
            v["deed"]["state"] == "done" && v["status"] == "ready" && v["total"] == 4
        });
        assert!(dir.path().join("новая папка").is_dir());
        let v = engine.files_view(0, 0, 50);
        let cur = v["cursor"].as_u64().unwrap() as usize;
        assert_eq!(v["rows"][cur]["display_name"], "новая папка");

        // 3. Duplicate mkdir fails with clear note and never overwrites.
        assert_eq!(engine.files_do(0, "mkdir", "", "новая папка")["ok"], true);
        wait_until(5_000, || {
            engine.files_view(0, 0, 50)["deed"]["state"] == "failed"
        });
        assert!(
            !engine.files_view(0, 0, 50)["deed"]["note"]
                .as_str()
                .unwrap()
                .is_empty()
        );

        // 4. touch creates hidden dotfile -> NOT silently hidden: hidden_by == "hidden",
        //    and toggling hidden immediately puts cursor on `.env` and clears hidden_by!
        assert_eq!(engine.files_do(0, "touch", "", ".env")["ok"], true);
        wait_until(5_000, || {
            let v = engine.files_view(0, 0, 50);
            v["deed"]["state"] == "done" && v["total_entries"] == 5
        });
        let v_hid = engine.files_view(0, 0, 50);
        assert_eq!(v_hid["deed"]["hidden_by"], "hidden");
        assert!(v_hid["deed"]["note"].as_str().unwrap().contains("скрыт"));
        engine.files_set(0, "hidden", "true");
        let v_shown = engine.files_view(0, 0, 50);
        assert_eq!(v_shown["deed"]["hidden_by"], "");
        let cur = v_shown["cursor"].as_u64().unwrap() as usize;
        assert_eq!(v_shown["rows"][cur]["display_name"], ".env");

        // 5. Rename with active filter that hides the new name reports hidden_by == "filter".
        engine.files_filter(0, "a.");
        let v_filt = engine.files_view(0, 0, 50);
        let key_a = v_filt["rows"][0]["key"].as_str().unwrap().to_owned();
        assert_eq!(
            engine.files_do(0, "rename", &key_a, "renamed_z.txt")["ok"],
            true
        );
        wait_until(5_000, || {
            let v = engine.files_view(0, 0, 50);
            v["deed"]["state"] == "done" && v["deed"]["what"] == "rename" && v["status"] == "ready"
        });
        let v_after_ren = engine.files_view(0, 0, 50);
        assert_eq!(v_after_ren["deed"]["hidden_by"], "filter");
        assert!(dir.path().join("renamed_z.txt").is_file());
        engine.files_filter(0, "");
        let v_unfilt = engine.files_view(0, 0, 50);
        assert_eq!(v_unfilt["deed"]["hidden_by"], "");
        let cur = v_unfilt["cursor"].as_u64().unwrap() as usize;
        assert_eq!(v_unfilt["rows"][cur]["display_name"], "renamed_z.txt");

        // 6. Remove requires confirmation: remove -> asking (nothing deleted!) -> confirm -> neighbor cursor.
        let idx_b = row_index_by_display(&v_unfilt, "b.txt");
        let key_b = v_unfilt["rows"][idx_b]["key"].as_str().unwrap().to_owned();
        assert_eq!(engine.files_do(0, "remove", &key_b, "")["ok"], true);
        let ask = engine.files_view(0, 0, 50);
        assert_eq!(ask["deed"]["state"], "asking");
        assert_eq!(ask["deed"]["files"], 1);
        assert_eq!(ask["deed"]["count"], 1);
        assert!(
            dir.path().join("b.txt").exists(),
            "asking must not delete yet"
        );

        // Cancel clears asking without deleting.
        assert_eq!(engine.files_do(0, "cancel", "", "")["ok"], true);
        assert!(
            engine.files_view(0, 0, 50)["deed"]
                .as_object()
                .unwrap()
                .is_empty()
        );
        assert!(dir.path().join("b.txt").exists());

        // Ask again and confirm -> b.txt removed, cursor moves to neighbor c.txt!
        assert_eq!(engine.files_do(0, "remove", &key_b, "")["ok"], true);
        assert_eq!(engine.files_do(0, "confirm", "", "")["ok"], true);
        wait_until(5_000, || {
            let v = engine.files_view(0, 0, 50);
            v["deed"]["state"] == "done" && v["status"] == "ready" && v["total_entries"] == 4
        });
        assert!(!dir.path().join("b.txt").exists());
        let after_del = engine.files_view(0, 0, 50);
        let cur = after_del["cursor"].as_u64().unwrap() as usize;
        assert_eq!(after_del["rows"][cur]["display_name"], "c.txt");
    }

    #[test]
    fn files_do_remove_batch_partial_errors_version_guard_and_dir_switch() {
        let engine = Engine::new(env!("CARGO_PKG_VERSION")).unwrap();
        let dir = tempfile::tempdir().unwrap();
        let other_dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("ok1.txt"), b"1").unwrap();
        std::fs::write(dir.path().join("changed.txt"), b"orig").unwrap();
        std::fs::create_dir(dir.path().join("nonempty")).unwrap();
        std::fs::write(dir.path().join("nonempty").join("keep.txt"), b"k").unwrap();
        std::fs::write(dir.path().join("ok2.txt"), b"2").unwrap();

        open_local(&engine, 0, dir.path(), "ready");

        // 1. Folder switch after asking invalidates confirmation (nothing deleted).
        let view = engine.files_view(0, 0, 50);
        let key_ok1 = view["rows"][row_index_by_display(&view, "ok1.txt")]["key"]
            .as_str()
            .unwrap()
            .to_owned();
        assert_eq!(engine.files_do(0, "remove", &key_ok1, "")["ok"], true);
        open_local(&engine, 0, other_dir.path(), "empty");
        assert_eq!(engine.files_do(0, "confirm", "", "")["ok"], false);
        assert!(dir.path().join("ok1.txt").exists());

        // 2. Select all 4 entries in dir, modify `changed.txt` between ask & confirm ->
        //    non-empty dir fails, changed file fails, ok1 and ok2 STILL get deleted (first failure doesn't hide rest)!
        open_local(&engine, 0, dir.path(), "ready");
        engine.files_pick(0, 0, "all");
        assert_eq!(engine.files_do(0, "remove", "", "")["ok"], true);
        let ask = engine.files_view(0, 0, 50);
        assert_eq!(ask["deed"]["state"], "asking");
        assert_eq!(ask["deed"]["count"], 4);
        assert_eq!(ask["deed"]["files"], 3);
        assert_eq!(ask["deed"]["dirs"], 1);

        std::fs::write(dir.path().join("changed.txt"), b"modified-size-longer").unwrap();

        assert_eq!(engine.files_do(0, "confirm", "", "")["ok"], true);
        wait_until(5_000, || {
            engine.files_view(0, 0, 50)["deed"]["state"] == "failed"
        });
        let res = engine.files_view(0, 0, 50);
        assert_eq!(res["deed"]["done"], 2);
        assert_eq!(res["deed"]["failed"], 2);
        assert!(!dir.path().join("ok1.txt").exists());
        assert!(!dir.path().join("ok2.txt").exists());
        assert!(dir.path().join("changed.txt").exists());
        assert!(dir.path().join("nonempty").exists());
        let details = res["deed"]["details"].as_array().unwrap();
        assert!(details.iter().any(|d| d["name"] == "nonempty"
            && d["ok"] == false
            && d["note"].as_str().unwrap().contains("терминал")));
        assert!(details.iter().any(|d| d["name"] == "changed.txt"
            && d["ok"] == false
            && d["note"].as_str().unwrap().contains("изменился")));
    }

    #[test]
    fn files_do_blocks_active_copy_and_temp_file_and_enforces_1000_limit() {
        let engine = Engine::new(env!("CARGO_PKG_VERSION")).unwrap();
        let src = tempfile::tempdir().unwrap();
        let dst = tempfile::tempdir().unwrap();
        std::fs::write(src.path().join("busy.bin"), b"source-bytes").unwrap();
        std::fs::write(dst.path().join(".rootrunner-part-t88-j1.tmp"), b"part").unwrap();

        open_local(&engine, 0, src.path(), "ready");
        open_local(&engine, 1, dst.path(), "ready");
        engine.files_set(1, "hidden", "true");

        let src_att = AttemptId::new(ProfileId(HERE), 1);
        let src_root = held(&engine.shared.desk)
            .panes
            .pane(PaneSide::Left)
            .location()
            .unwrap()
            .root
            .id
            .clone();
        let src_dir = held(&engine.shared.desk)
            .panes
            .pane(PaneSide::Left)
            .location()
            .unwrap()
            .path
            .clone();
        let dst_root = held(&engine.shared.desk)
            .panes
            .pane(PaneSide::Right)
            .location()
            .unwrap()
            .root
            .id
            .clone();
        let dst_dir = held(&engine.shared.desk)
            .panes
            .pane(PaneSide::Right)
            .location()
            .unwrap()
            .path
            .clone();

        let mut carrier = VirtualCarrier::new(CarrierId(1), CarrierLimits::default()).unwrap();
        carrier
            .load_explicit(
                CarrierSource {
                    profile: ProfileId(HERE),
                    attempt: src_att,
                    project: project(),
                    root: src_root,
                    labels: EndpointLabels::new(LOCAL_HOST, LOCAL_USER, "", ""),
                },
                vec![
                    rootrunner_files::CarrierItem::new(
                        src_dir
                            .join(RawName::from_str_checked("busy.bin").unwrap())
                            .unwrap(),
                        FileVersion::new(12, Some(100)),
                    )
                    .unwrap(),
                ],
            )
            .unwrap();
        let dest_ctx = rootrunner_files::DestinationContext::new(
            src_att,
            project(),
            dst_root,
            dst_dir,
            EndpointLabels::new(LOCAL_HOST, LOCAL_USER, "", ""),
            Some(1024 * 1024),
            Default::default(),
        );
        let plan = TransferPlan::build(&carrier, dest_ctx).unwrap();
        let mut queue = TransferQueue::from_plan(
            TransferId(88),
            CarrierId(1),
            &plan,
            TransferLimits::default(),
        )
        .unwrap();
        queue.start();
        let dummy = Store::local(src_att);
        held(&engine.shared.desk).copies.push(Copy {
            id: 88,
            queue,
            courier: Arc::new(Courier::new(dummy.clone(), dummy)),
            wake: Arc::new(Notify::new()),
            source: HERE,
            dest: HERE,
            gone: false,
            busy: true,
        });

        // Deleting or renaming source file of active copy is refused!
        let v0 = engine.files_view(0, 0, 10);
        let key_busy = v0["rows"][0]["key"].as_str().unwrap().to_owned();
        let del_src = engine.files_do(0, "remove", &key_busy, "");
        assert_eq!(del_src["ok"], false);
        assert!(del_src["note"].as_str().unwrap().contains("копируется"));
        let ren_src = engine.files_do(0, "rename", &key_busy, "other.bin");
        assert_eq!(ren_src["ok"], false);

        // Deleting or renaming temp file of active copy is refused!
        let v1 = engine.files_view(1, 0, 10);
        let key_tmp = v1["rows"][0]["key"].as_str().unwrap().to_owned();
        let del_tmp = engine.files_do(1, "remove", &key_tmp, "");
        assert_eq!(del_tmp["ok"], false);
        assert!(del_tmp["note"].as_str().unwrap().contains("временный"));
        let ren_tmp = engine.files_do(1, "rename", &key_tmp, "stolen.tmp");
        assert_eq!(ren_tmp["ok"], false);

        // 1001 selected entries rejected before asking!
        let entries: Vec<_> = (0..1001)
            .map(|i| {
                rootrunner_files::DirEntry::regular_file(
                    RawName::from_str_checked(&format!("f{i:04}.txt")).unwrap(),
                    Some(1),
                    Some(10),
                )
            })
            .collect();
        {
            let mut desk = held(&engine.shared.desk);
            desk.copies.clear();
            let pane = desk.panes.pane_mut(PaneSide::Left);
            pane.load_synthetic_entries(entries).unwrap();
            pane.select_all_visible();
        }
        let over = engine.files_do(0, "remove", "", "");
        assert_eq!(over["ok"], false);
        assert!(over["note"].as_str().unwrap().contains("1000"));
    }

    #[test]
    fn leaving_the_folder_waits_for_the_deletion() {
        let engine = Engine::new(env!("CARGO_PKG_VERSION")).unwrap();
        let dir = tempfile::tempdir().unwrap();
        for k in 0..300 {
            std::fs::write(dir.path().join(format!("{k:03}")), b"x").unwrap();
        }
        open_local(&engine, 0, dir.path(), "ready");
        engine.files_pick(0, 0, "all");
        assert_eq!(engine.files_do(0, "remove", "", "")["ok"], true);
        // Рабочее состояние держим сами, чтобы проверка не зависела от скорости диска.
        held(&engine.shared.desk).deeds[0].as_mut().unwrap().state = DeedState::Working;
        assert!(!engine.files_go(0, "up", ""));
        assert!(!engine.files_go(0, "back", ""));
        engine.files_open(0, HERE, String::new());
        let desk = held(&engine.shared.desk);
        assert!(desk.opening[0].is_none());
        assert_eq!(desk.deeds[0].as_ref().unwrap().count, 300);
    }

    #[test]
    fn files_do_verify_after_disconnect_reports_done_failed_and_unknown_accurately() {
        let engine = Engine::new(env!("CARGO_PKG_VERSION")).unwrap();
        let dir = tempfile::tempdir().unwrap();
        std::fs::create_dir(dir.path().join("created_before_drop")).unwrap();
        std::fs::write(dir.path().join("nonempty_touch.txt"), b"someone-wrote").unwrap();
        std::fs::write(dir.path().join("still_old.txt"), b"v1").unwrap();
        open_local(&engine, 0, dir.path(), "ready");

        let (attempt, root, rel_dir, open_dir_id, asked_seq) = {
            let desk = held(&engine.shared.desk);
            let pane = desk.panes.pane(PaneSide::Left);
            let loc = pane.location().unwrap();
            (
                loc.attempt,
                loc.root.id.clone(),
                loc.path.clone(),
                pane.open_dir_id(),
                desk.asked[0],
            )
        };
        let store = engine.runtime.block_on(engine.shared.store(HERE)).unwrap();

        // Case 1: mkdir already landed on disk before disconnect -> verify_deed reports Done!
        let make_unknown = |id: u64, what: DeedKind, verify: VerifyPending| {
            let mut desk = held(&engine.shared.desk);
            desk.deeds[0] = Some(Deed {
                id,
                what,
                state: DeedState::Unknown,
                profile: HERE,
                attempt,
                open_dir_id,
                asked_seq,
                root: root.clone(),
                dir: rel_dir.clone(),
                host: LOCAL_HOST.into(),
                user: LOCAL_USER.into(),
                is_root: false,
                path: dir.path().to_string_lossy().into_owned(),
                place: LOCAL_HOST.into(),
                name: "x".into(),
                from_name: String::new(),
                target_raw: None,
                names: vec!["x".into()],
                count: 1,
                done: 0,
                failed: 0,
                files: 0,
                dirs: 1,
                links: 0,
                other: 0,
                hidden_by: DeedHiddenBy::None,
                base_done_note: String::new(),
                note: "unknown".into(),
                details: Vec::new(),
                pending_delete: None,
                cancel_batch: None,
                verify: Some(verify),
            });
        };

        let mk = |s: &str| RawName::from_str_checked(s).unwrap();
        make_unknown(
            501,
            DeedKind::Mkdir,
            VerifyPending::Mkdir {
                name: mk("created_before_drop"),
            },
        );
        engine.runtime.block_on(engine.shared.clone().verify_deed(
            0,
            501,
            store.clone(),
            root.clone(),
            rel_dir.clone(),
            VerifyPending::Mkdir {
                name: mk("created_before_drop"),
            },
        ));
        assert_eq!(engine.files_view(0, 0, 10)["deed"]["state"], "done");

        // Case 2: mkdir never happened -> verify_deed reports Failed!
        make_unknown(
            502,
            DeedKind::Mkdir,
            VerifyPending::Mkdir {
                name: mk("never_created"),
            },
        );
        engine.runtime.block_on(engine.shared.clone().verify_deed(
            0,
            502,
            store.clone(),
            root.clone(),
            rel_dir.clone(),
            VerifyPending::Mkdir {
                name: mk("never_created"),
            },
        ));
        assert_eq!(engine.files_view(0, 0, 10)["deed"]["state"], "failed");

        // Case 3: touch where a non-empty file exists on disk -> stays Unknown!
        make_unknown(
            503,
            DeedKind::Touch,
            VerifyPending::Touch {
                name: mk("nonempty_touch.txt"),
            },
        );
        engine.runtime.block_on(engine.shared.clone().verify_deed(
            0,
            503,
            store.clone(),
            root.clone(),
            rel_dir.clone(),
            VerifyPending::Touch {
                name: mk("nonempty_touch.txt"),
            },
        ));
        assert_eq!(engine.files_view(0, 0, 10)["deed"]["state"], "unknown");

        // Case 4: rename did not happen (`still_old.txt` untouched, target absent) -> Failed!
        let old_info = engine
            .runtime
            .block_on(store.stat_entry(&root, &rel_dir, &mk("still_old.txt")))
            .unwrap()
            .unwrap();
        let v_ren = VerifyPending::Rename {
            from: mk("still_old.txt"),
            to: mk("never_renamed.txt"),
            from_kind: EntryKind::RegularFile,
            from_version: old_info.version,
        };
        make_unknown(504, DeedKind::Rename, v_ren.clone());
        engine.runtime.block_on(engine.shared.clone().verify_deed(
            0,
            504,
            store.clone(),
            root.clone(),
            rel_dir.clone(),
            v_ren,
        ));
        assert_eq!(engine.files_view(0, 0, 10)["deed"]["state"], "failed");

        // Case 5: late verification for an old deed_id after pane moved away does NOT touch new pane!
        let other = tempfile::tempdir().unwrap();
        open_local(&engine, 0, other.path(), "empty");
        engine.runtime.block_on(engine.shared.clone().verify_deed(
            0,
            501,
            store,
            root,
            rel_dir,
            VerifyPending::Mkdir {
                name: mk("created_before_drop"),
            },
        ));
        assert!(
            engine.files_view(0, 0, 10)["deed"]
                .as_object()
                .unwrap()
                .is_empty()
        );
    }
}
