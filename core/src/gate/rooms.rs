mod space;

use super::{Binding, Call, INVALID, Piece, Put, Reply, Rooms, Sources, UNKNOWN, session::data};
use crate::{
    Attempt,
    agent::{self, Item, ItemEdit, Pose, Project, ProjectEdit, Source, SourceKind},
    ssh::{self, Remote},
};
use serde_json::{Value, json};
use space::Space;
use std::collections::BTreeSet;

const READ: &str = "Не удалось прочитать состояние на сервере.";
const RIGHTS: &str = "Нужны права редактора комнаты.";
const OCCUPIED: &str = "Предмет уже подключён. Его нельзя изменить или убрать.";
const PAGE: usize = 24;
const BATCH: usize = 40;

struct Plan {
    projects: Vec<Project>,
    items: Vec<Item>,
}

async fn read(remote: &Remote, attempt: Attempt) -> Result<Plan, String> {
    let mut watch = remote.watch_world(attempt).await.map_err(|_| READ)?;
    let first = watch.next().await.map_err(|_| READ)?;
    Ok(Plan {
        projects: first.projects.ok_or(READ)?,
        items: first.items.ok_or(READ)?,
    })
}

fn describe(item: &Item) -> Value {
    json!({"id":item.id,"project":item.project,"revision":item.revision,
        "kind":item.kind,"look":item.look,"mm":item.pose.position_mm,"yaw":item.pose.yaw_deg,
        "size_mm":space::size(&item.kind,&item.look),"source":item.source,"view":item.view,"mark":item.mark})
}

fn page(
    mut rows: impl Iterator<Item = Value>,
    offset: Option<usize>,
) -> (Vec<Value>, Option<usize>) {
    let from = offset.unwrap_or(0);
    let slice = rows.by_ref().skip(from).take(PAGE).collect();
    (slice, rows.next().and_then(|_| from.checked_add(PAGE)))
}

impl Plan {
    fn item(&self, id: &str) -> Option<&Item> {
        self.items.iter().find(|i| i.id == id)
    }

    fn blueprint(&self, args: Rooms) -> Reply {
        let selected = |name: &str| args.project.as_ref().is_none_or(|p| p == name);
        let mut projects: Vec<_> = self
            .projects
            .iter()
            .filter(|p| selected(&p.name))
            .map(|p| {
                json!({
                    "project": p.name, "room": p.room, "floor": p.floor,
                    "bare": p.bare, "path": p.path
                })
            })
            .collect();
        if projects.is_empty() && args.project.is_some() {
            return Err("Проект не найден.".into());
        }
        let (items, next) = page(
            self.items
                .iter()
                .filter(|i| selected(&i.project))
                .map(describe),
            args.offset,
        );
        // Keep the overview small when many rooms exist. Detail one room on request.
        if projects.len() == 1 && projects[0]["bare"] == true {
            let space = Space::new(
                self.items
                    .iter()
                    .filter(|i| projects[0]["project"] == i.project),
            );
            projects[0]["free"] = space.free();
            projects[0]["keep_clear"] = space::ways();
        }
        Ok(
            json!({"projects":projects,"items":items,"next":next,"looks":space::looks(),
            "hint":space::HINT}),
        )
    }

    /// Everything that can be refused without asking the server again.
    fn edit(&self, project: &str, a: Piece, known: Option<&Catalog>) -> Result<ItemEdit, String> {
        let old = self.item(&a.id);
        if old.map_or(0, |i| i.revision) != a.base.unwrap_or(0) {
            return Err(conflict(old));
        }
        if old.is_some_and(|i| i.source.is_some()) {
            return Err(OCCUPIED.into());
        }
        let pose = Pose {
            position_mm: a.mm,
            yaw_deg: a.yaw.unwrap_or(0),
        };
        let space = Space::new(
            self.items
                .iter()
                .filter(|i| i.project == project && i.id != a.id),
        );
        space.fits(&a.kind, &a.look, pose)?;
        let source = a.source.map(|b| binding(b, known)).transpose()?;
        let edit = ItemEdit {
            id: a.id,
            base: a.base.unwrap_or(0),
            project: project.into(),
            kind: a.kind,
            look: a.look,
            source,
            view: a.view.unwrap_or_else(|| "auto".into()),
            mark: None,
            pose,
            gentle: true,
        };
        compatible(&edit)?;
        if !edit.valid() {
            return Err("Имя id — латиница, цифры, _ и -, до 64 знаков.".into());
        }
        Ok(edit)
    }
}

const KINDS: &str = "app, folder, unit, container, compose, process";

/// A source as the catalog knows it. The path may be left out while the name is unique.
fn binding(b: Binding, known: Option<&Catalog>) -> Result<Source, String> {
    let kind = SourceKind::parse(&b.kind)
        .ok_or_else(|| format!("Нет источника kind={:?}. Есть: {KINDS}.", b.kind))?;
    if kind == SourceKind::Folder {
        // A folder is named by its path.
        let path = b.path.unwrap_or(b.name);
        let source = Source {
            kind,
            name: path.clone(),
            path: Some(path),
        };
        return if source.valid() {
            Ok(source)
        } else {
            Err("Папке нужен полный путь от корня.".into())
        };
    }
    known.ok_or(READ)?.resolve(kind, &b.name, b.path.as_deref())
}

fn compatible(edit: &ItemEdit) -> Result<(), String> {
    use SourceKind::*;
    let Some(source) = &edit.source else {
        return if edit.view == "auto" {
            Ok(())
        } else {
            Err("Показание view выбирают вместе с источником source.".into())
        };
    };
    let kind = source.kind;
    let (fits, wanted) = match edit.kind.as_str() {
        "screen" => (true, ""),
        "rack" => (kind != Folder, "любой источник, кроме folder"),
        "cabinet" => (kind == Folder, "folder"),
        "breaker" => (
            matches!(kind, Unit | Container | Compose),
            "unit, container или compose",
        ),
        _ => (false, "ничего, это мебель"),
    };
    if !fits {
        return Err(format!("К {} подключается: {wanted}.", edit.kind));
    }
    let views: &[&str] = match kind {
        Unit | Container | Compose | Process if edit.kind == "screen" => {
            &["auto", "state", "load", "log"]
        }
        Unit | Container | Compose | Process => &["auto", "state", "load"],
        Folder => &["auto", "space", "tank"],
        App => &["auto", "app"],
    };
    if views.contains(&edit.view.as_str()) {
        Ok(())
    } else {
        Err(format!(
            "Для {} с источником {} есть view: {}.",
            edit.kind,
            kind.as_str(),
            views.join(", ")
        ))
    }
}

struct Entry {
    source: Source,
    /// What a person would call it, when the name alone does not say.
    title: Option<String>,
    state: Option<&'static str>,
    detail: Option<String>,
    /// The user's own programs first, idle parts of the system last.
    rank: u8,
}

const IDLE: u8 = 4;

struct Catalog {
    status: Value,
    failed: Vec<&'static str>,
    rows: Vec<Entry>,
}

async fn catalog(
    remote: &Remote,
    attempt: Attempt,
    plan: &Plan,
    units: &[String],
) -> Result<Catalog, String> {
    let reader = remote.source_reader(attempt).map_err(|_| READ)?;
    let c = reader.catalog_with(units).await.map_err(|_| READ)?;
    Ok(Catalog::new(c, plan))
}

impl Catalog {
    fn new(c: ssh::Catalog, plan: &Plan) -> Self {
        let status = json!({"docker":c.docker,"units":c.units,"processes":c.processes});
        let failed = [
            ("docker", &c.docker),
            ("units", &c.units),
            ("processes", &c.processes),
        ]
        .into_iter()
        .filter(|(_, part)| matches!(part.status, ssh::Status::Unavailable))
        .map(|(name, _)| name)
        .collect();
        let mut rows = Vec::new();
        let mut folders: BTreeSet<_> = plan
            .projects
            .iter()
            .filter(|p| !p.path.is_empty())
            .map(|p| p.path.clone())
            .collect();
        let plain = |kind, name, path, rank| Entry {
            source: Source { kind, name, path },
            title: None,
            state: None,
            detail: None,
            rank,
        };
        let mut parts = c.loose;
        for app in c.apps {
            folders.insert(app.path.clone());
            rows.push(plain(SourceKind::App, app.name, Some(app.path), 0));
            parts.extend(app.sources);
        }
        for path in folders {
            rows.push(plain(SourceKind::Folder, path.clone(), Some(path), 2));
        }
        for row in parts {
            let Some(kind) = SourceKind::parse(row.kind) else {
                continue;
            };
            let rank = match row.state {
                _ if row.own || row.path.is_some() || kind != SourceKind::Unit => 1,
                "failed" | "restarting" => 1,
                "running" => 3,
                _ => IDLE,
            };
            rows.push(Entry {
                title: (kind == SourceKind::Process && row.name != row.r#ref).then_some(row.name),
                source: Source {
                    kind,
                    name: row.r#ref,
                    path: row.path,
                },
                state: Some(row.state),
                detail: Some(row.detail),
                rank,
            });
        }
        rows.retain(|row| row.source.valid());
        rows.sort_by_key(|row| row.rank);
        Self {
            status,
            failed,
            rows,
        }
    }

    fn search(self, args: Sources) -> Reply {
        let query = args.query.unwrap_or_default().to_lowercase();
        let words: Vec<_> = query.split_whitespace().collect();
        let all = self.rows.len();
        let rows: Vec<_> = self
            .rows
            .into_iter()
            .filter(|row| {
                let text = [
                    Some(row.source.kind.as_str()),
                    Some(&row.source.name),
                    row.source.path.as_deref(),
                    row.title.as_deref(),
                    row.state,
                ]
                .into_iter()
                .flatten()
                .collect::<Vec<_>>()
                .join("\n")
                .to_lowercase();
                words.iter().all(|word| text.contains(word))
                    && (!words.is_empty() || row.rank < IDLE)
            })
            .collect();
        let total = rows.len();
        let hidden = if words.is_empty() { all - total } else { 0 };
        let rows = rows.into_iter().map(|row| {
            let mut out = json!({"source":row.source});
            let extra = [
                ("title", row.title),
                ("state", row.state.map(str::to_owned)),
                ("detail", row.detail),
            ];
            for (key, value) in extra {
                if let Some(value) =
                    value.filter(|v| Some(v.as_str()) != row.state || key == "state")
                {
                    out[key] = value.into();
                }
            }
            out
        });
        let (rows, next) = page(rows, args.offset);
        Ok(
            json!({"status":self.status,"total":total,"idle_system_units_hidden":hidden,
            "rows":rows,"next":next}),
        )
    }

    fn resolve(&self, kind: SourceKind, name: &str, path: Option<&str>) -> Result<Source, String> {
        let named: Vec<_> = self
            .rows
            .iter()
            .map(|row| &row.source)
            .filter(|s| s.kind == kind && s.name == name)
            .collect();
        let exact: Vec<_> = named
            .iter()
            .filter(|s| path.is_none() || s.path.as_deref() == path)
            .collect();
        match exact[..] {
            [one] => return Ok((**one).clone()),
            [] => {}
            [first, ..] if exact.iter().all(|s| s == &first) => {
                return Err(format!(
                    "Процесс {name} в этой папке запущен от нескольких пользователей, показания не различить."
                ));
            }
            _ => {
                let paths: Vec<_> = exact.iter().filter_map(|s| s.path.as_deref()).collect();
                return Err(format!(
                    "{name} есть в нескольких папках, укажите path: {}.",
                    paths.join(", ")
                ));
            }
        }
        let section = match kind {
            SourceKind::Unit => "units",
            SourceKind::Process => "processes",
            _ => "docker",
        };
        if kind != SourceKind::App && self.failed.contains(&section) {
            return Err(format!(
                "Сервер сейчас не ответил на запрос {section}. Повторите позже."
            ));
        }
        if let [only] = named[..] {
            return Err(match &only.path {
                Some(path) => format!("У {name} другой путь: {path}."),
                None => format!("У {name} нет пути, уберите path."),
            });
        }
        let near: Vec<_> = self
            .rows
            .iter()
            .filter(|row| {
                let known = row.source.name.to_lowercase();
                let asked = name.to_lowercase();
                let last = asked.rsplit('/').next().unwrap_or(&asked);
                let stem = last.strip_suffix(".service").unwrap_or(last);
                !stem.is_empty()
                    && (known.contains(stem)
                        || row.title.as_deref().is_some_and(|t| t.contains(stem)))
            })
            .take(4)
            .map(|row| format!("{} {}", row.source.kind.as_str(), row.source.name))
            .collect();
        Err(if near.is_empty() {
            format!(
                "На сервере нет {} {name}. Найдите его через sources.",
                kind.as_str()
            )
        } else {
            format!(
                "На сервере нет {} {name}. Похожие: {}.",
                kind.as_str(),
                near.join(", ")
            )
        })
    }
}

async fn check_folder(remote: &Remote, attempt: Attempt, path: &str) -> Result<(), String> {
    let disk = remote
        .source_reader(attempt)
        .map_err(|_| READ)?
        .disk(path)
        .await
        .map_err(|_| format!("Не удалось прочитать папку {path}."))?;
    match disk.status {
        ssh::Status::Ok => Ok(()),
        ssh::Status::Absent => Err(format!("Папки {path} на сервере нет.")),
        ssh::Status::Denied => Err(format!("Нет прав на папку {path}.")),
        ssh::Status::Unavailable => Err(format!("Не удалось прочитать папку {path}.")),
    }
}

fn conflict(now: Option<&Item>) -> String {
    json!({"error":"conflict","current":data(now.map(describe).unwrap_or(Value::Null))}).to_string()
}

async fn changed(
    result: Result<(), ssh::Error>,
    remote: &Remote,
    attempt: Attempt,
    id: &str,
) -> Reply {
    use agent::Error::*;
    match result {
        Ok(()) => Ok(json!({"saved":true})),
        Err(ssh::Error::World(Conflict)) if id.is_empty() => Err("Проект уже существует.".into()),
        Err(ssh::Error::World(Conflict)) => {
            let now = read(remote, attempt).await?;
            Err(conflict(now.item(id)))
        }
        Err(ssh::Error::World(Occupied)) => Err(OCCUPIED.into()),
        Err(ssh::Error::World(Denied) | ssh::Error::AgentDenied) => Err(RIGHTS.into()),
        Err(ssh::Error::World(Full)) => Err("Достигнут предел проектов или предметов.".into()),
        Err(ssh::Error::World(_)) => Err(INVALID.into()),
        Err(_) => Err(UNKNOWN.into()),
    }
}

async fn put(remote: &mut Remote, attempt: Attempt, mut plan: Plan, a: Put) -> Reply {
    if a.items.is_empty() || a.items.len() > BATCH {
        return Err(format!("В items — от 1 до {BATCH} предметов."));
    }
    if !plan.projects.iter().any(|p| p.name == a.project) {
        return Err("Проект не найден. Создайте его через room_create.".into());
    }
    if !plan.projects.iter().any(|p| p.bare && p.name == a.project) {
        return Err("Для расстановки нужна комната без готовой обстановки.".into());
    }
    // One look at the server answers for every item of the call.
    let bound = || a.items.iter().filter_map(|i| i.source.as_ref());
    let units: Vec<_> = bound()
        .filter(|s| s.kind == SourceKind::Unit.as_str())
        .map(|s| s.name.clone())
        .collect();
    let known = if bound().any(|s| s.kind != SourceKind::Folder.as_str()) {
        Some(catalog(remote, attempt, &plan, &units).await?)
    } else {
        None
    };
    let many = a.items.len() > 1;
    let mut answers = Vec::new();
    let mut placed = Vec::new();
    for piece in a.items {
        let id = piece.id.clone();
        let done = async {
            let edit = plan.edit(&a.project, piece, known.as_ref())?;
            if let Some(source) = edit
                .source
                .as_ref()
                .filter(|s| s.kind == SourceKind::Folder)
            {
                check_folder(remote, attempt, &source.name).await?;
            }
            let saved = remote.put_item(attempt, &edit).await;
            changed(saved, remote, attempt, &edit.id).await?;
            Ok::<_, String>(edit)
        }
        .await;
        match done {
            Ok(edit) => {
                let others = plan.items.iter();
                let notes = Space::new(others.filter(|i| i.project == a.project && i.id != id))
                    .hidden(&id, &edit.kind, &edit.look, edit.pose);
                plan.items.retain(|i| i.id != id);
                plan.items.push(Item {
                    id: id.clone(),
                    project: edit.project.clone(),
                    kind: edit.kind.clone(),
                    look: edit.look.clone(),
                    view: edit.view.clone(),
                    source: edit.source.clone(),
                    mark: None,
                    pose: edit.pose,
                    revision: edit.base + 1,
                });
                placed.push(edit);
                answers.push((id, Ok(notes)));
            }
            // The state is unknown for this item and for everything after it.
            Err(e) if e == UNKNOWN => return Err(e),
            Err(e) => answers.push((id, Err(e))),
        }
    }
    if placed.is_empty() && !many {
        return Err(answers.remove(0).1.unwrap_err());
    }
    // An identical edit is acknowledged without incrementing the revision.
    let current = read(remote, attempt).await.map_err(|_| UNKNOWN)?;
    let mut failed = 0;
    let results: Vec<_> = answers
        .into_iter()
        .map(|(id, answer)| {
            let answer = answer.and_then(|notes| {
                let saved = current.item(&id);
                // The last edit of this id is the one that has to be there.
                let edit = placed.iter().rev().find(|e| e.id == id);
                match (saved, edit) {
                    (Some(saved), Some(edit)) if same(saved, edit) => Ok((saved.revision, notes)),
                    _ => Err(conflict(saved)),
                }
            });
            match answer {
                Ok((revision, notes)) if notes.is_empty() => json!({"id":id,"revision":revision}),
                Ok((revision, notes)) => json!({"id":id,"revision":revision,"notes":notes}),
                Err(e) => {
                    failed += 1;
                    json!({"id":id,"error":e})
                }
            }
        })
        .collect();
    if !many && let Some(error) = results[0]["error"].as_str() {
        return Err(error.into());
    }
    Ok(json!({"placed":results.len() - failed,"failed":failed,"results":results}))
}

fn same(saved: &Item, edit: &ItemEdit) -> bool {
    saved.pose == edit.pose
        && saved.source == edit.source
        && saved.project == edit.project
        && saved.kind == edit.kind
        && saved.look == edit.look
        && saved.view == edit.view
}

pub(super) async fn handle(remote: &mut Remote, attempt: Attempt, call: Call) -> Reply {
    if call.changes() && !remote.can_edit_layout(attempt) {
        return Err(RIGHTS.into());
    }
    let plan = read(remote, attempt).await?;
    match call {
        Call::Rooms(a) => plan.blueprint(a),
        Call::Sources(a) => catalog(remote, attempt, &plan, &[]).await?.search(a),
        Call::RoomCreate(a) => {
            if plan.projects.iter().any(|p| p.name == a.project) {
                return Err("Проект уже существует.".into());
            }
            let edit = ProjectEdit {
                name: a.project,
                room: a.room,
                floor: a.floor,
                path: a.path.unwrap_or_default(),
                bare: true,
            }
            .create_only();
            changed(
                remote.save_project(attempt, &edit).await,
                remote,
                attempt,
                "",
            )
            .await
        }
        Call::ItemPut(a) => put(remote, attempt, plan, a).await,
        Call::ItemRemove(a) => {
            let Some(item) = plan.item(&a.id) else {
                return Err(conflict(None));
            };
            if item.revision != a.base {
                return Err(conflict(Some(item)));
            }
            if item.source.is_some() {
                return Err(OCCUPIED.into());
            }
            changed(
                remote.remove_item(attempt, &a.id, a.base, true).await,
                remote,
                attempt,
                &a.id,
            )
            .await
        }
        _ => Err(INVALID.into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn plan() -> Plan {
        let project: Project = serde_json::from_value(
            json!({"name":"shop","room":"Shop","floor":0,"path":"/srv/shop",
                "bare":true,"active":null,"release":null,"stage":null,"changed_at":null}),
        )
        .unwrap();
        Plan {
            projects: vec![project],
            items: Vec::new(),
        }
    }

    fn known() -> Catalog {
        let entry =
            |kind, name: &str, path: Option<&str>, title: Option<&str>, state, rank| Entry {
                source: Source {
                    kind,
                    name: name.into(),
                    path: path.map(str::to_owned),
                },
                title: title.map(str::to_owned),
                state: Some(state),
                detail: Some(state.into()),
                rank,
            };
        use SourceKind::*;
        Catalog {
            status: json!({}),
            failed: vec!["docker"],
            rows: vec![
                entry(
                    Process,
                    "python3",
                    Some("/srv/bot"),
                    Some("bot.py"),
                    "running",
                    1,
                ),
                entry(Process, "python3", Some("/srv/two"), None, "running", 1),
                entry(Unit, "api.service", Some("/srv/api"), None, "failed", 1),
                entry(Process, "node", Some("/srv/n"), None, "running", 1),
                entry(Process, "node", Some("/srv/n"), None, "running", 1),
                entry(Unit, "apt.service", None, None, "stopped", IDLE),
            ],
        }
    }

    fn piece(extra: Value) -> Piece {
        let mut all = json!({"id":"a","kind":"screen","look":"wall","mm":[0,1700,-5000]});
        all.as_object_mut()
            .unwrap()
            .extend(extra.as_object().unwrap().clone());
        serde_json::from_value(all).unwrap()
    }

    #[test]
    fn an_omitted_path_is_found_and_a_doubt_is_named() {
        let known = known();
        let find = |kind, name, path| known.resolve(kind, name, path);
        use SourceKind::*;
        let api = find(Unit, "api.service", None).unwrap();
        assert_eq!(api.path.as_deref(), Some("/srv/api"));
        assert!(find(Process, "python3", Some("/srv/bot")).is_ok());
        for (kind, name, path, part) in [
            (Process, "python3", None, "укажите path: /srv/bot, /srv/two"),
            (Process, "python3", Some("/x"), "На сервере нет"),
            (Process, "node", None, "нескольких пользователей"),
            (Unit, "api.service", Some("/x"), "другой путь: /srv/api"),
            (Unit, "apt.service", Some("/x"), "нет пути"),
            (Unit, "api", None, "Похожие: unit api.service"),
            (Unit, "bot", None, "Похожие: process python3"),
            (Unit, "zzz", None, "через sources"),
            (Container, "web", None, "не ответил"),
        ] {
            let error = find(kind, name, path).unwrap_err();
            assert!(error.contains(part), "{error}");
        }
    }

    #[test]
    fn idle_system_units_only_answer_a_query() {
        let ask = |query: Option<&str>| {
            let args = Sources {
                server: 1,
                query: query.map(str::to_owned),
                offset: None,
            };
            known().search(args).unwrap()
        };
        let all = ask(None);
        assert_eq!(
            (&all["total"], &all["idle_system_units_hidden"]),
            (&json!(5), &json!(1))
        );
        assert_eq!(all["rows"][0]["title"], "bot.py");
        assert!(all["rows"][2].get("detail").is_none());
        assert_eq!(ask(Some("apt"))["total"], 1);
        assert_eq!(ask(Some("BOT.py process"))["total"], 1);
        assert_eq!(ask(Some("failed api"))["total"], 1);
    }

    #[test]
    fn refusals_say_what_to_change() {
        let known = known();
        let edit = |extra| plan().edit("shop", piece(extra), Some(&known));
        let api = json!({"kind":"unit","name":"api.service"});
        let bot = json!({"kind":"process","name":"python3","path":"/srv/bot"});
        assert!(edit(json!({"source":api,"view":"log"})).is_ok());
        assert!(edit(json!({"source":bot,"view":"log"})).is_ok());
        let floor = |kind: &str, look: &str, extra: Value| {
            let mut all = json!({"kind":kind,"look":look,"mm":[0,0,0]});
            all.as_object_mut()
                .unwrap()
                .extend(extra.as_object().unwrap().clone());
            all
        };
        for (extra, part) in [
            (json!({"look":"screen/wall"}), "Есть: desk, stand, wall"),
            (json!({"view":"log"}), "вместе с источником"),
            (
                json!({"source":api,"view":"space"}),
                "auto, state, load, log",
            ),
            (
                json!({"source":{"kind":"service","name":"api"}}),
                "Есть: app, folder",
            ),
            (
                json!({"source":{"kind":"folder","name":"srv"}}),
                "полный путь",
            ),
            (json!({"id":"a b"}), "латиница"),
            (json!({"base":3}), "conflict"),
            (
                floor("rack", "tall", json!({"source":api,"view":"log"})),
                "view: auto, state, load",
            ),
            (
                floor("cabinet", "shelves", json!({"source":api})),
                "подключается: folder",
            ),
            (floor("plant", "pot", json!({"source":api})), "это мебель"),
        ] {
            let error = edit(extra).unwrap_err();
            assert!(error.contains(part), "{error}");
        }
        let folder = json!({"source":{"kind":"folder","name":"/srv/backups"}});
        let placed = edit(floor("cabinet", "shelves", folder)).unwrap();
        assert_eq!(placed.source.unwrap().path.as_deref(), Some("/srv/backups"));
    }
}
