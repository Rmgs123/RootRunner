//! Room sources are private to the SSH login. No environment, file contents or
//! unfiltered diagnostics in the wire format. Of the executable arguments only
//! the script's file name, and only for interpreters.
use super::{Attempt, Error, Link, Operation, Remote, install, racks::ended};
use serde::Serialize;
use std::{
    collections::{BTreeMap, BTreeSet},
    fmt::Write,
    sync::Arc,
    time::Duration,
};
use tokio::time::timeout;

pub struct SourceReader(Arc<Link>);

const NAMED: usize = 64;

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum FolderError {
    #[error("invalid absolute directory path")]
    InvalidPath,
    #[error(transparent)]
    Ssh(#[from] Error),
}

impl Remote {
    /// Like the rack monitor, only available for the current shared world.
    pub fn source_reader(&self, attempt: Attempt) -> Result<SourceReader, Error> {
        self.ready(attempt, Operation::ViewWorld)
            .cloned()
            .map(SourceReader)
    }
}

impl SourceReader {
    // Each call opens its own channel after the caller unlocks Remote.
    async fn read(&self, script: &str, seconds: u64) -> Result<Vec<String>, Error> {
        let mut lines = Vec::new();
        timeout(
            Duration::from_secs(seconds),
            install::run(
                &self.0,
                install::AS_USER,
                &script.replace('\r', ""),
                |line| {
                    lines.push(line.to_owned());
                },
            ),
        )
        .await
        .map_err(|_| Error::Timeout)?
        .map_err(|_| Error::Channel)?;
        Ok(lines)
    }

    pub async fn catalog(&self) -> Result<Catalog, Error> {
        self.catalog_with(&[]).await
    }

    /// Also reports these systemd units while they are stopped and unloaded.
    pub async fn catalog_with(&self, units: &[String]) -> Result<Catalog, Error> {
        let lines = self.read(&catalog_script(units), 18).await?;
        Ok(catalog(lines.iter().map(String::as_str)))
    }

    /// The fast poll. Does not start du or replace the last size measurement.
    pub async fn disk(&self, path: &str) -> Result<Folder, FolderError> {
        self.space(path, false).await
    }

    /// Disk and an independently bounded directory walk, in one channel.
    pub async fn folder(&self, path: &str) -> Result<Folder, FolderError> {
        self.space(path, true).await
    }

    async fn space(&self, path: &str, measure: bool) -> Result<Folder, FolderError> {
        let script = space_script(path, measure).ok_or(FolderError::InvalidPath)?;
        let lines = self.read(&script, if measure { 14 } else { 8 }).await?;
        Ok(folder(path, lines.iter().map(String::as_str)))
    }
}

#[derive(Debug, Default, PartialEq, Eq, Serialize, Clone, Copy)]
#[serde(rename_all = "lowercase")]
pub enum Status {
    Ok,
    Denied,
    Absent,
    #[default]
    Unavailable,
}

impl Status {
    fn parse(value: &str) -> Self {
        match value {
            "ok" => Self::Ok,
            "denied" => Self::Denied,
            "absent" => Self::Absent,
            _ => Self::Unavailable,
        }
    }
}

#[derive(Debug, Default, Serialize)]
pub struct Section {
    pub status: Status,
    pub cut: bool,
}

#[derive(Debug, Default, Serialize)]
pub struct Catalog {
    pub measured_at: Option<u64>,
    pub docker: Section,
    pub units: Section,
    pub processes: Section,
    pub apps: Vec<Application>,
    pub loose: Vec<Source>,
}

#[derive(Debug, Serialize)]
pub struct Application {
    pub key: String,
    pub name: String,
    pub path: String,
    pub inside: Option<String>,
    pub sources: Vec<Source>,
}

#[derive(Debug, Serialize)]
pub struct Source {
    pub key: String,
    pub kind: &'static str,
    pub r#ref: String,
    pub path: Option<String>,
    pub name: String,
    pub state: &'static str,
    pub detail: String,
    pub user: Option<String>,
    pub id: Option<String>,
    /// A service set up on this machine, not by a package.
    #[serde(skip)]
    pub own: bool,
}

#[derive(Debug, Default, Serialize)]
pub struct Folder {
    pub key: String,
    pub path: String,
    pub status: Status,
    pub used: Option<u64>,
    pub partial: bool,
    pub measured_at: Option<u64>,
    pub limit: Option<u64>,
    pub disk: Option<Disk>,
    pub top: Vec<Child>,
}

#[derive(Debug, Serialize)]
pub struct Disk {
    pub mount: String,
    pub total: u64,
    pub free: u64,
}

#[derive(Debug, Serialize)]
pub struct Child {
    pub name: String,
    pub bytes: u64,
}

fn plain(s: &str, max: usize) -> bool {
    !s.is_empty()
        && s.len() <= max
        && !s.chars().any(|c| {
            c.is_control()
                || matches!(
                    c,
                    '\u{061c}' | '\u{200b}'..='\u{200f}' | '\u{2028}'..='\u{202e}'
                    | '\u{2060}'..='\u{206f}' | '\u{feff}' | '\u{fffd}'
                )
        })
}

fn absolute(path: &str) -> bool {
    path.starts_with('/')
        && plain(path, 4095)
        && path
            .split('/')
            .all(|part| part != ".." && part.len() <= 255)
}

/// Only names systemd itself could print, in single quotes. Others are dropped.
fn catalog_script(units: &[String]) -> String {
    let names: Vec<_> = units
        .iter()
        .filter(|name| token(name) && name.ends_with(".service") && !name.starts_with('-'))
        .take(NAMED)
        .map(|name| format!("'{name}'"))
        .collect();
    include_str!("sources.sh").replace("@UNITS@", &names.join(" "))
}

fn space_script(path: &str, measure: bool) -> Option<String> {
    if !absolute(path) {
        return None;
    }
    let mut hex = String::with_capacity(path.len() * 2);
    for b in path.bytes() {
        write!(hex, "{b:02x}").ok()?;
    }
    Some(
        include_str!("space.sh")
            .replace("@HEX@", &hex)
            .replace("@SIZE@", if measure { "1" } else { "0" }),
    )
}

// Escaped systemd unit IDs can contain a literal backslash (e.g. \x2d).
fn token(value: &str) -> bool {
    plain(value, 255)
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b".-_:@\\".contains(&b))
}

fn directory(path: &str) -> Option<Option<String>> {
    if path.is_empty() || path == "~" {
        return Some(None);
    }
    if !absolute(path) {
        return None;
    }
    let parts: Vec<_> = path
        .split('/')
        .filter(|p| !matches!(*p, "" | "."))
        .collect();
    Some((!parts.is_empty()).then(|| format!("/{}", parts.join("/"))))
}

fn container(line: &str) -> Option<Source> {
    let [id, name, phase, status, project, service, dir]: [String; 7] =
        serde_json::from_str(line).ok()?;
    if id.len() != 64
        || !id.bytes().all(|b| b.is_ascii_hexdigit())
        || !token(&name)
        || !token(&phase)
        || !plain(&status, 512)
        || (!project.is_empty() && !token(&project))
        || (!service.is_empty() && !token(&service))
    {
        return None;
    }
    let path = directory(&dir)?;
    let (kind, reference, name, path) = if !project.is_empty() && !service.is_empty() {
        ("compose", format!("{project}/{service}"), service, path)
    } else {
        ("container", name.clone(), name, None)
    };
    // Use the same state vocabulary as racks, never the raw ps status text.
    let (state, detail) = match phase.as_str() {
        "running" if status.contains("(unhealthy)") => ("failed", "running · unhealthy".into()),
        "running" if status.contains("(health: starting)") => {
            ("changing", "running · health: starting".into())
        }
        "running" if status.contains("(healthy)") => ("running", "running · healthy".into()),
        "running" => ("running", phase),
        "restarting" => ("restarting", phase),
        "dead" => ("failed", phase),
        "exited" if let Some(end) = ended(&status) => end,
        "exited" | "created" | "paused" => ("stopped", phase),
        "removing" => ("changing", phase),
        _ => ("unknown", phase),
    };
    Some(Source {
        key: format!("{kind}:{}:{reference}", path.as_deref().unwrap_or_default()),
        kind,
        r#ref: reference,
        path,
        name,
        state,
        detail,
        user: None,
        id: Some(id),
        own: true,
    })
}

fn unit(line: &str) -> Option<(u32, Source)> {
    let [name, active, sub, result, user, dir, pid, own]: [&str; 8] = fields(line)?;
    if !token(name)
        || !name.ends_with(".service")
        || name == ".service"
        || !token(active)
        || !token(sub)
        || (!result.is_empty() && !token(result))
        || (!user.is_empty() && !plain(user, 255))
    {
        return None;
    }
    // systemctl show uses ! for a WorkingDirectory that may be missing.
    let path = directory(dir.strip_prefix(['!', '-']).unwrap_or(dir))?
        // Rescue shells of systemd itself sit in /root on every server. They
        // are not somebody's application there.
        .filter(|_| !matches!(name, "emergency.service" | "rescue.service"));
    let state = match (active, sub) {
        ("failed", _) => "failed",
        (_, "auto-restart" | "auto-restart-queued") => "restarting",
        ("active", "exited") => "completed",
        ("active", _) => "running",
        ("inactive", _) => "stopped",
        ("activating" | "deactivating" | "reloading" | "refreshing", _) => "changing",
        _ => "unknown",
    };
    let mut detail = active.to_owned();
    if active != sub {
        detail.push_str(&format!(" · {sub}"));
    }
    if !result.is_empty() && result != "success" {
        detail.push_str(&format!(" · {result}"));
    }
    Some((
        pid.parse().ok()?,
        Source {
            key: format!("unit:{}:{name}", path.as_deref().unwrap_or_default()),
            kind: "unit",
            r#ref: name.into(),
            path,
            name: name.into(),
            state,
            detail,
            user: (!user.is_empty()).then(|| user.into()),
            id: None,
            own: own == "1",
        },
    ))
}

fn fields<const N: usize>(line: &str) -> Option<[&str; N]> {
    line.split('\t').collect::<Vec<_>>().try_into().ok()
}

struct Process {
    name: String,
    script: String,
    user: String,
    path: String,
    service: String,
    pid: u32,
}

fn process(line: &str) -> Option<Process> {
    let [name, user, dir, service, pid, script] = fields(line)?;
    if !plain(name, 255) || !plain(user, 255) || !token(service) || !absolute(dir) || !token(script)
    {
        return None;
    }
    Some(Process {
        name: name.into(),
        script: script.into(),
        user: user.into(),
        path: dir.into(),
        service: service.into(),
        pid: pid.parse::<u32>().ok().filter(|n| *n > 0)?,
    })
}

// Refuse missing/duplicate end markers. Broken rows never suppress good
// peers or convert a probe failure into a successful empty inventory.
struct Rows<T> {
    status: Option<Status>,
    cut: bool,
    bytes: usize,
    rows: Vec<T>,
}

impl<T> Default for Rows<T> {
    fn default() -> Self {
        Self {
            status: None,
            cut: false,
            bytes: 0,
            rows: Vec::new(),
        }
    }
}

impl<T> Rows<T> {
    fn push(&mut self, raw: &str, count: usize, budget: usize, parse: fn(&str) -> Option<T>) {
        self.bytes += raw.len();
        if self.rows.len() < count
            && self.bytes <= budget
            && self.status.is_none()
            && let Some(row) = parse(raw)
        {
            self.rows.push(row);
        } else {
            self.cut = true;
        }
    }

    fn end(&mut self, value: &str) {
        self.status = Some(if self.status.is_some() {
            Status::Unavailable
        } else {
            Status::parse(value)
        });
    }

    fn finish(mut self) -> (Section, Vec<T>) {
        let mut status = self.status.unwrap_or_default();
        if status == Status::Ok && self.cut && self.rows.is_empty() {
            status = Status::Unavailable;
        }
        if status != Status::Ok {
            self.rows.clear();
        }
        (
            Section {
                status,
                cut: self.cut,
            },
            self.rows,
        )
    }
}

fn catalog<'a>(lines: impl Iterator<Item = &'a str>) -> Catalog {
    let (mut boxes, mut services, mut tasks) = (Rows::default(), Rows::default(), Rows::default());
    let mut measured_at = None;
    for line in lines {
        let Some((tag, value)) = line.split_once(' ') else {
            continue;
        };
        match tag {
            "time" => measured_at = counter(value),
            "box" => boxes.push(value, 64, 20000, container),
            "unit" => services.push(value, 192, 23000, unit),
            "proc" => tasks.push(value, 256, 18000, process),
            "docker" => boxes.end(value),
            "units" => services.end(value),
            "processes" => tasks.end(value),
            "cut" if value == "box" => boxes.cut = true,
            "cut" if value == "unit" => services.cut = true,
            "cut" if value == "proc" => tasks.cut = true,
            _ => {}
        }
    }
    let (docker, mut rows) = boxes.finish();
    let (units, services) = services.finish();
    let (processes, tasks) = tasks.finish();
    rows.extend(free_processes(tasks, &services));
    rows.extend(services.into_iter().map(|(_, source)| source));
    let (apps, loose) = group(rows);
    Catalog {
        measured_at,
        docker,
        units,
        processes,
        apps,
        loose,
    }
}

// What they start is somebody's program, although it stays in their group.
const LAUNCHERS: [&str; 4] = [
    "cron.service",
    "crond.service",
    "cronie.service",
    "atd.service",
];

fn free_processes(tasks: Vec<Process>, services: &[(u32, Source)]) -> Vec<Source> {
    let mut counts = BTreeMap::<_, (u32, BTreeSet<String>)>::new();
    for Process {
        name,
        script,
        user,
        path,
        service,
        pid,
    } in tasks
    {
        if path == "/"
            || matches!(
                name.trim_start_matches('-'),
                "sh" | "bash"
                    | "dash"
                    | "zsh"
                    | "fish"
                    | "ksh"
                    | "tcsh"
                    | "csh"
                    | "sshd"
                    | "sshd-session"
                    | "login"
                    | "cron"
                    | "crond"
                    | "CRON"
                    | "atd"
            )
            || services.iter().any(|(main, s)| {
                *main == pid || (s.name == service && !LAUNCHERS.contains(&&*service))
            })
        {
            continue;
        }
        let (count, scripts) = counts.entry((path, name, user)).or_default();
        *count += 1;
        scripts.insert(script);
    }
    counts
        .into_iter()
        .map(|((path, name, user), (n, scripts))| {
            let word = match (n % 100, n % 10) {
                (11..=14, _) => "процессов",
                (_, 1) => "процесс",
                (_, 2..=4) => "процесса",
                _ => "процессов",
            };
            // The reference stays the program: one interpreter in one folder.
            let title = match scripts.first().filter(|s| scripts.len() == 1 && *s != "-") {
                Some(script) => script.clone(),
                None => name.clone(),
            };
            Source {
                key: format!("process:{path}:{name}"),
                kind: "process",
                r#ref: name,
                name: title,
                path: Some(path),
                user: Some(user),
                state: "running",
                detail: format!("{n} {word}"),
                id: None,
                own: true,
            }
        })
        .collect()
}

fn group(rows: Vec<Source>) -> (Vec<Application>, Vec<Source>) {
    let mut groups = BTreeMap::<_, Vec<Source>>::new();
    let mut loose = Vec::new();
    for row in rows {
        let Some(path) = &row.path else {
            loose.push(row);
            continue;
        };
        // One directory can host multiple Compose projects or independent programs.
        let name = match row.kind {
            "compose" => row.r#ref.split('/').next().unwrap_or(&row.name),
            "unit" => row.name.strip_suffix(".service").unwrap_or(&row.name),
            _ => &row.r#ref,
        };
        groups
            .entry((path.clone(), name.to_owned()))
            .or_default()
            .push(row);
    }
    let paths: BTreeSet<_> = groups.keys().map(|(path, _)| path.clone()).collect();
    let mut apps = Vec::new();
    for ((path, name), mut sources) in groups {
        let inside = path
            .rmatch_indices('/')
            .map(|(i, _)| &path[..i])
            .find(|dir| paths.contains(*dir))
            .map(str::to_owned);
        sources.sort_by(|a, b| (&a.key, &a.id).cmp(&(&b.key, &b.id)));
        apps.push(Application {
            key: format!("app:{path}:{name}"),
            name,
            path,
            inside,
            sources,
        });
    }
    loose.sort_by(|a, b| a.key.cmp(&b.key));
    (apps, loose)
}

fn counter(raw: &str) -> Option<u64> {
    raw.parse().ok().filter(|n| *n <= i64::MAX as u64)
}

fn disk(raw: &str) -> Option<Disk> {
    let [values, mount, "."] = fields(raw)? else {
        return None;
    };
    if !absolute(mount) {
        return None;
    }
    let [size, blocks, avail]: [&str; 3] = values.split(' ').collect::<Vec<_>>().try_into().ok()?;
    let size = counter(size)?;
    let total = counter(blocks)?.checked_mul(size)?;
    let free = counter(avail)?.checked_mul(size)?;
    (size > 0 && free <= total && total <= i64::MAX as u64).then(|| Disk {
        mount: mount.into(),
        total,
        free,
    })
}

fn folder<'a>(path: &str, lines: impl Iterator<Item = &'a str>) -> Folder {
    let mut result = Folder {
        key: format!("folder:{path}:"),
        path: path.into(),
        ..Folder::default()
    };
    let mut status = None;
    let mut used = None;
    for line in lines {
        let Some((tag, raw)) = line.split_once(' ') else {
            continue;
        };
        match tag {
            "folder" => {
                status = Some(if status.is_none() {
                    Status::parse(raw)
                } else {
                    Status::Unavailable
                })
            }
            "disk" => result.disk = disk(raw),
            "used" => used = counter(raw),
            "measured" => {
                if let Some((partial, stamp)) = raw.split_once(' ')
                    && matches!(partial, "0" | "1")
                    && let (Some(bytes), Some(at)) = (used, counter(stamp))
                {
                    result.used = Some(bytes);
                    result.measured_at = Some(at);
                    result.partial = partial == "1";
                }
            }
            "top" if result.top.len() < 8 => {
                if let Some([bytes, name, "."]) = fields(raw)
                    && plain(name, 255)
                    && !name.contains('/')
                    && !matches!(name, "." | "..")
                    && let Some(bytes) = counter(bytes)
                {
                    result.top.push(Child {
                        name: name.into(),
                        bytes,
                    });
                }
            }
            _ => {}
        }
    }
    result.status = status.unwrap_or_default();
    if result.status == Status::Ok && result.disk.is_none() && result.used.is_none() {
        result.status = Status::Unavailable;
    }
    if result.status != Status::Ok {
        result.disk = None;
        result.used = None;
        result.partial = false;
        result.measured_at = None;
    }
    if result.used.is_none() {
        result.top.clear();
    }
    result
        .top
        .sort_by_key(|child| std::cmp::Reverse(child.bytes));
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const UNIT: &str = "unit api.service\tactive\trunning\tsuccess\twww-data\t/srv/app\t123\t1";
    const PROC: &str = "proc python3\toperator1\t/srv/app/bot\t-\t111\t-";
    const DISK: &str = "disk 4096 256 0\t/srv/app\t.";

    #[test]
    fn named_units_never_become_shell_code() {
        let script = catalog_script(
            &[
                "shop.service",
                "a'; reboot; '.service",
                "$(reboot).service",
                "-H.service",
                "a b.service",
                "x\ny.service",
                "ssh.socket",
                r"dev-a\x2db.service",
            ]
            .map(String::from),
        );
        assert!(script.contains(r"show 'shop.service' 'dev-a\x2db.service' '*.service'"));
        assert!(!script.contains("reboot"));
        assert!(catalog_script(&[]).contains("show  '*.service'"));
    }

    fn docker_row(name: &str, project: &str, service: &str, path: &str) -> String {
        format!(
            "box {}",
            json!([
                name[..1].repeat(64),
                name,
                "running",
                "Up 5 hours (healthy)",
                project,
                service,
                path
            ])
        )
    }

    #[test]
    fn separate_status_and_completion_for_every_probe() {
        for (raw, expected) in [
            ("ok", Status::Ok),
            ("denied", Status::Denied),
            ("absent", Status::Absent),
            ("unavailable", Status::Unavailable),
            ("garbage", Status::Unavailable),
        ] {
            let input =
                format!("time 123\ndocker {raw}\n{UNIT}\nunits {raw}\n{PROC}\nprocesses {raw}");
            let result = catalog(input.lines());
            assert_eq!(result.measured_at, Some(123));
            for section in [&result.docker, &result.units, &result.processes] {
                assert_eq!(section.status, expected);
            }
            assert_eq!(result.apps.is_empty(), expected != Status::Ok);
            let f = folder(
                "/srv/app",
                [DISK, "used 1", "measured 0 42", &format!("folder {raw}")].into_iter(),
            );
            assert_eq!(f.status, expected);
            assert_eq!(
                f.disk.is_some() && f.used == Some(1),
                expected == Status::Ok
            );
        }
        let one = catalog([UNIT, "units ok", "docker denied", PROC].into_iter());
        assert_eq!(one.docker.status, Status::Denied);
        assert_eq!(one.processes.status, Status::Unavailable);
        assert_eq!(one.apps.len(), 1);
        assert_eq!(one.apps[0].sources[0].key, "unit:/srv/app:api.service");
        assert_eq!(
            catalog(["units ok", "units ok"].into_iter()).units.status,
            Status::Unavailable
        );
    }

    #[test]
    fn rescue_shells_of_systemd_are_not_applications() {
        let row = |name| format!("unit {name}\tinactive\tdead\tsuccess\t\t-/root\t0\t0");
        let rows = ["emergency.service", "rescue.service", "mine.service"].map(row);
        let one = catalog(rows.iter().map(String::as_str).chain(["units ok"]));
        assert_eq!(one.apps.len(), 1);
        assert_eq!(one.apps[0].name, "mine");
        assert!(one.loose.iter().all(|source| source.path.is_none()));
        assert_eq!(one.loose.len(), 2);
    }

    #[test]
    fn states_match_racks_and_only_show_the_reason() {
        for (phase, status, expected, detail) in [
            (
                "running",
                "Up 3 days (unhealthy)",
                "failed",
                "running · unhealthy",
            ),
            (
                "running",
                "Up 1 second (health: starting)",
                "changing",
                "running · health: starting",
            ),
            ("restarting", "Restarting (1)", "restarting", "restarting"),
            ("exited", "Exited (0) 4 months ago", "stopped", "exit 0"),
            (
                "exited",
                "Exited (137) 2 seconds ago",
                "stopped",
                "exit 137",
            ),
            (
                "exited",
                "Exited (143) 2 seconds ago",
                "stopped",
                "exit 143",
            ),
            ("exited", "Exited (2) 2 seconds ago", "failed", "exit 2"),
            (
                "exited",
                "OOM (137) 2 seconds ago",
                "failed",
                "exit 137 · OOM",
            ),
            ("future", "untrusted description", "unknown", "future"),
        ] {
            let raw = json!(["a".repeat(64), "web", phase, status, "", "", ""]);
            let source = container(&raw.to_string()).unwrap();
            assert_eq!((source.state, source.detail.as_str()), (expected, detail));
        }
        for (active, sub, expected) in [
            ("failed", "failed", "failed"),
            ("activating", "auto-restart", "restarting"),
            ("active", "exited", "completed"),
            ("active", "running", "running"),
            ("deactivating", "stop", "changing"),
            ("inactive", "dead", "stopped"),
            ("future", "other", "unknown"),
        ] {
            let raw = format!("worker.service\t{active}\t{sub}\tsuccess\t\t!/srv/a b=c\t0\t1");
            let (_, source) = unit(&raw).unwrap();
            assert_eq!(source.state, expected);
            assert_eq!(source.path.as_deref(), Some("/srv/a b=c"));
        }
    }

    #[test]
    fn folder_peers_nearest_ancestor_and_compose_replicas() {
        let c = catalog(
            [
                docker_row("aaa", "shop", "web", "/srv/app/").as_str(),
                &docker_row("bbb", "shop", "db", "/srv/app"),
                &docker_row("ccc", "shop", "web", "/srv/app"),
                &docker_row("ddd", "billing", "web", "/srv/app"),
                &docker_row("eee", "", "", ""),
                &docker_row("fff", "legacy", "web", ""),
                "docker ok",
                UNIT,
                "unit sys.service\tactive\trunning\tsuccess\t\t\t0\t0",
                "units ok",
                PROC,
                "proc mail\tu\t/srv/app/bot\t-\t112\t-",
                "proc go\tu\t/srv/app/bot/bin/sub\t-\t113\t-",
                "proc mail\tu\t/srv/application\t-\t114\t-",
                "processes ok",
            ]
            .into_iter(),
        );
        assert_eq!(c.apps.iter().filter(|a| a.path == "/srv/app").count(), 3);
        let app = |name: &str| c.apps.iter().find(|a| a.name == name).unwrap();
        assert_eq!(app("shop").key, "app:/srv/app:shop");
        assert_eq!(app("shop").sources.len(), 3);
        assert_eq!(app("go").inside.as_deref(), Some("/srv/app/bot"));
        assert_eq!(app("python3").inside.as_deref(), Some("/srv/app"));
        assert_eq!(
            c.apps.iter().filter(|a| a.path == "/srv/app/bot").count(),
            2
        );
        assert!(
            c.apps
                .iter()
                .find(|a| a.path == "/srv/application")
                .unwrap()
                .inside
                .is_none()
        );
        assert_eq!(
            c.loose.iter().map(|s| s.key.as_str()).collect::<Vec<_>>(),
            ["compose::legacy/web", "container::eee", "unit::sys.service"]
        );
        assert_eq!(
            serde_json::to_value(&app("billing").sources[0]).unwrap(),
            json!({
                "key":"compose:/srv/app:billing/web","kind":"compose","ref":"billing/web",
                "path":"/srv/app","name":"web","state":"running","detail":"running · healthy",
                "user":null,"id":"d".repeat(64)
            })
        );
    }

    #[test]
    fn suppress_service_members_login_shells_and_root_cwd_without_merging_users() {
        let c = catalog(
            [
                UNIT,
                "units ok",
                PROC,
                "proc python3\toperator1\t/srv/app/bot\t-\t115\t-",
                "proc python3\toperator2\t/srv/app/bot\t-\t116\t-",
                "proc task\tu\t/srv/app\t-\t123\t-",
                "proc child\tu\t/srv/app\tapi.service\t124\t-",
                "proc -bash\tu\t/home/user\t-\t125\t-",
                "proc sleep\tu\t/\t-\t126\t-",
                "processes ok",
            ]
            .into_iter(),
        );
        assert_eq!(c.apps.len(), 2);
        let workers = &c.apps[1].sources;
        assert_eq!(workers.len(), 2);
        assert_eq!(workers[0].key, "process:/srv/app/bot:python3");
        assert_eq!(workers[0].detail, "2 процесса");
        assert_eq!(workers[1].detail, "1 процесс");
        assert_ne!(workers[0].user, workers[1].user);
    }

    #[test]
    fn scripts_name_interpreters_and_cron_jobs_stay_visible() {
        let c = catalog(
            [
                "unit cron.service\tactive\trunning\tsuccess\t\t\t50\t0",
                "unit own.service\tactive\trunning\tsuccess\t\t\t51\t1",
                "units ok",
                "proc cron\troot\t/var/spool/cron\tcron.service\t50\t-",
                "proc cron\troot\t/var/spool/cron\tcron.service\t70\t-",
                "proc python3\tbot\t/srv/bot\tcron.service\t60\tbot.py",
                "proc python3\tbot\t/srv/bot\t-\t61\tbot.py",
                "proc node\tu\t/srv/two\t-\t62\ta.js",
                "proc node\tu\t/srv/two\t-\t63\tb.js",
                "processes ok",
            ]
            .into_iter(),
        );
        assert_eq!(c.apps.len(), 2);
        let (bot, two) = (&c.apps[0], &c.apps[1]);
        assert_eq!((bot.name.as_str(), bot.sources.len()), ("python3", 1));
        let (name, r#ref) = (&bot.sources[0].name, &bot.sources[0].r#ref);
        assert_eq!((name.as_str(), r#ref.as_str()), ("bot.py", "python3"));
        assert_eq!(bot.sources[0].detail, "2 процесса");
        assert_eq!(two.sources[0].name, "node");
        let own: Vec<_> = c.loose.iter().map(|s| s.own).collect();
        assert_eq!(own, [false, true]);
    }

    #[test]
    fn untrusted_names_and_malformed_rows_do_not_reach_json() {
        for bad in [
            "\x1b[31m",
            "\u{009b}",
            "\u{061c}",
            "\u{200e}",
            "\u{200f}",
            "\u{202e}",
            "\u{2066}",
            "\u{2028}",
            "\nrr-done",
            "\t",
            "\0",
        ] {
            let row = docker_row("aaa", "shop", "api", &format!("/app{bad}"));
            let c = catalog(
                [
                    row.as_str(),
                    "docker ok",
                    &UNIT.replace("api", &format!("api{bad}")),
                    "units ok",
                    &PROC.replace("python3", &format!("python3{bad}")),
                    "processes ok",
                ]
                .into_iter(),
            );
            assert!(c.apps.is_empty() && c.loose.is_empty());
            assert!(c.units.cut && c.processes.cut && c.docker.cut);
            assert!(!absolute(&format!("/srv/{bad}")));
        }
        let c = catalog(
            [
                "garbage",
                "box junk",
                "docker ok",
                UNIT,
                "unit bad",
                "units ok",
                PROC,
                "cut proc",
                "processes ok",
            ]
            .into_iter(),
        );
        assert_eq!(c.docker.status, Status::Unavailable);
        assert!(c.processes.cut && c.units.cut && c.apps.len() == 2);
        assert!(container("[]").is_none());
        assert!(unit("x\ty").is_none());
    }

    #[test]
    fn byte_and_row_budgets_are_independent() {
        let mut input = String::new();
        for n in 1..=270 {
            writeln!(input, "proc worker{n}\tu\t/srv\t-\t{n}\t-").unwrap();
        }
        let long = format!("/{}", "x".repeat(200));
        for n in 1..=120 {
            writeln!(
                input,
                "unit x{n}.service\tactive\trunning\tsuccess\t\t{long}\t0\t1"
            )
            .unwrap();
        }
        input.push_str("units ok\nprocesses ok\ndocker absent");
        let c = catalog(input.lines());
        assert!(c.processes.cut && c.units.cut && !c.docker.cut);
        assert_eq!(c.apps.iter().filter(|a| a.path == "/srv").count(), 256);
        assert!((1..120).contains(&c.apps.iter().filter(|a| a.path == long).count()));
    }

    #[test]
    fn path_never_enters_script_as_shell_syntax() {
        for path in [
            "",
            "relative",
            "-",
            "../p",
            "/..",
            "/a/..",
            "/a/../b",
            "/a\nb",
            "/a\rb",
            "/a\0",
            &format!("/{}", "a".repeat(256)),
        ] {
            assert!(space_script(path, true).is_none());
        }
        let path = "/-выбор ' \" $(touch RR_SENTINEL) | \\ ";
        let script = space_script(path, true).unwrap();
        assert!(!script.contains("RR_SENTINEL"));
        let hex = script
            .split_once("hex='")
            .unwrap()
            .1
            .split_once('\'')
            .unwrap()
            .0;
        assert_eq!(hex.len(), path.len() * 2);
        assert!(hex.bytes().all(|c| c.is_ascii_hexdigit()));
        assert!(space_script("/", false).is_some());
    }

    #[test]
    fn timeout_does_not_commit_a_size_or_children_and_does_not_hide_disk() {
        let f = folder(
            "/srv/app",
            [DISK, "top 42\tfoo\t.", "used 42", "folder ok"].into_iter(),
        );
        assert_eq!(
            serde_json::to_value(f).unwrap(),
            json!({
                "key":"folder:/srv/app:","path":"/srv/app","status":"ok","used":null,
                "partial":false,"measured_at":null,"limit":null,"top":[],
                "disk":{"mount":"/srv/app","total":1048576,"free":0}
            })
        );
        let f = folder("/", ["used 0", "measured 0 123", "folder ok"].into_iter());
        assert!(f.disk.is_none() && f.used == Some(0) && !f.partial);
        for values in [
            "1 1 2",
            "18446744073709551615 2 0",
            "0 1 0",
            "1 2 -1",
            "8192 9000000000000000 0",
        ] {
            assert!(disk(&format!("{values}\t/\t.")).is_none());
        }
        let mut raw = String::from("used 640\ntop 27\t../x\t.\ntop 0\tbad\u{202e}\t.\n");
        for i in 1..=12 {
            writeln!(raw, "top {i}\tname {i}\t.").unwrap();
        }
        raw.push_str("measured 1 999\nfolder ok");
        let f = folder("/x", raw.lines());
        assert!(f.partial && f.disk.is_none());
        assert_eq!(f.top.len(), 8);
        assert!(f.top.iter().all(|item| item.name.starts_with("name ")));
        assert_eq!(f.measured_at, Some(999));
    }
}
