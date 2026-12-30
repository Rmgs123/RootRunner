mod space;

use super::{Binding, Call, INVALID, Put, Reply, Rooms, Sources, UNKNOWN, session::data};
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
        }
        Ok(
            json!({"projects":projects,"items":items,"next":next,"looks":space::looks(),
            "hint":"Select one bare project for sample free slots. Floor y=0, x +/-6500, z +/-5000. Walls face inward."}),
        )
    }

    fn edit(&self, a: Put) -> Result<ItemEdit, String> {
        let old = self.item(&a.id);
        if old.map_or(0, |i| i.revision) != a.base {
            return Err(conflict(old));
        }
        if old.is_some_and(|i| i.source.is_some()) {
            return Err(OCCUPIED.into());
        }
        if !self.projects.iter().any(|p| p.bare && p.name == a.project) {
            return Err("Для расстановки нужна комната без готовой обстановки.".into());
        }
        let source = a.source.map(binding).transpose()?;
        let edit = ItemEdit {
            id: a.id,
            base: a.base,
            project: a.project,
            kind: a.kind,
            look: a.look,
            source,
            view: a.view.unwrap_or_else(|| "auto".into()),
            mark: None,
            pose: Pose {
                position_mm: a.mm,
                yaw_deg: a.yaw,
            },
            gentle: true,
        };
        if !edit.valid() || !compatible(&edit) {
            return Err(INVALID.into());
        }
        let space = Space::new(
            self.items
                .iter()
                .filter(|i| i.project == edit.project && i.id != edit.id),
        );
        if !space.fits(&edit.kind, &edit.look, edit.pose) {
            return Err("Предмет не помещается. Сверьте место, поворот и проходы в rooms.".into());
        }
        Ok(edit)
    }
}

fn binding(b: Binding) -> Result<Source, String> {
    let kind = SourceKind::parse(&b.kind).ok_or(INVALID)?;
    Ok(Source {
        kind,
        name: b.name,
        path: b.path,
    })
}

fn compatible(edit: &ItemEdit) -> bool {
    use SourceKind::*;
    let Some(source) = &edit.source else {
        return edit.view == "auto";
    };
    let kind = source.kind;
    let fits = match edit.kind.as_str() {
        "screen" => true,
        "rack" => kind != Folder,
        "cabinet" => kind == Folder,
        "breaker" => matches!(kind, Unit | Container | Compose),
        _ => false,
    };
    fits && match edit.view.as_str() {
        "auto" => true,
        "log" => edit.kind == "screen" && matches!(kind, Unit | Container | Compose),
        "load" | "state" => matches!(kind, Unit | Container | Compose | Process),
        "space" | "tank" => kind == Folder,
        "app" => kind == App,
        _ => false,
    }
}

struct Catalog {
    status: Value,
    rows: Vec<(Source, Option<&'static str>)>,
}

async fn catalog(
    remote: &Remote,
    attempt: Attempt,
    plan: &Plan,
    units: &[String],
) -> Result<Catalog, String> {
    let reader = remote.source_reader(attempt).map_err(|_| READ)?;
    let c = reader.catalog_with(units).await.map_err(|_| READ)?;
    let status = json!({"docker":c.docker,"units":c.units,"processes":c.processes});
    let mut rows = Vec::new();
    let mut folders: BTreeSet<_> = plan
        .projects
        .iter()
        .filter(|p| !p.path.is_empty())
        .map(|p| p.path.clone())
        .collect();
    let mut parts = c.loose;
    for app in c.apps {
        folders.insert(app.path.clone());
        rows.push((
            Source {
                kind: SourceKind::App,
                name: app.name,
                path: Some(app.path),
            },
            None,
        ));
        parts.extend(app.sources);
    }
    for path in folders {
        rows.push((
            Source {
                kind: SourceKind::Folder,
                name: path.clone(),
                path: Some(path),
            },
            None,
        ));
    }
    for row in parts {
        if let Some(kind) = SourceKind::parse(row.kind) {
            rows.push((
                Source {
                    kind,
                    name: row.r#ref,
                    path: row.path,
                },
                Some(row.state),
            ));
        }
    }
    rows.retain(|(source, _)| source.valid());
    Ok(Catalog { status, rows })
}

impl Catalog {
    fn search(self, args: Sources) -> Reply {
        let q = args.query.unwrap_or_default().to_lowercase();
        let rows = self
            .rows
            .into_iter()
            .filter(|(s, _)| {
                s.kind.as_str().contains(&q)
                    || s.name.to_lowercase().contains(&q)
                    || s.path
                        .as_ref()
                        .is_some_and(|p| p.to_lowercase().contains(&q))
            })
            .map(|(s, state)| json!({"source":s,"state":state}));
        let (rows, next) = page(rows, args.offset);
        Ok(json!({"status":self.status,"rows":rows,"next":next}))
    }
}

async fn check_source(
    remote: &Remote,
    attempt: Attempt,
    plan: &Plan,
    s: &Source,
) -> Result<(), String> {
    let missing = "Источник недоступен. Сверьте имя и путь в sources.";
    if s.kind == SourceKind::Folder {
        if s.path.as_ref() != Some(&s.name) {
            return Err(INVALID.into());
        }
        let disk = remote
            .source_reader(attempt)
            .map_err(|_| READ)?
            .disk(&s.name)
            .await
            .map_err(|_| missing)?;
        if disk.status != ssh::Status::Ok {
            return Err(missing.into());
        }
        return Ok(());
    }
    let names = if s.kind == SourceKind::Unit {
        std::slice::from_ref(&s.name)
    } else {
        &[]
    };
    let c = catalog(remote, attempt, plan, names).await?;
    let count = c.rows.iter().filter(|(found, _)| found == s).count();
    match (count, s.kind) {
        (0, _) => Err(missing.into()),
        (2.., SourceKind::Process) => Err("Несколько совпадений процесса.".into()),
        _ => Ok(()),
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
        Call::ItemPut(a) => {
            let edit = plan.edit(a)?;
            if let Some(s) = &edit.source {
                check_source(remote, attempt, &plan, s).await?;
            }
            changed(
                remote.put_item(attempt, &edit).await,
                remote,
                attempt,
                &edit.id,
            )
            .await?;
            // An identical edit is acknowledged without incrementing the revision.
            let current = read(remote, attempt).await.map_err(|_| UNKNOWN)?;
            let Some(saved) = current.item(&edit.id) else {
                return Err(conflict(None));
            };
            if saved.pose != edit.pose
                || saved.source != edit.source
                || saved.project != edit.project
                || saved.kind != edit.kind
                || saved.look != edit.look
                || saved.view != edit.view
            {
                return Err(conflict(Some(saved)));
            }
            Ok(json!({"id":edit.id,"revision":saved.revision}))
        }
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
