//! Commands for people and deploy scripts on the server itself.
use std::{
    io,
    path::Path,
    time::{SystemTime, UNIX_EPOCH},
};

use rootrunner_core::agent::{
    Machine, Project, Report, Stage,
    local::{self, CallError},
};
use tokio::{net::UnixStream, time::timeout};

use super::{RUN, Result, SOCKET};

const RELEASE: &str = env!("CARGO_PKG_VERSION");

fn ask<T>(
    work: impl AsyncFnOnce(&mut UnixStream) -> std::result::Result<T, CallError>,
) -> Result<T> {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?
        .block_on(async {
            let socket = Path::new(RUN).join(SOCKET);
            let mut stream = UnixStream::connect(socket).await.map_err(|error| {
                match error.kind() {
                    io::ErrorKind::PermissionDenied => {
                        "this user is not in the rootrunner-agent group (sign in again after joining)"
                    }
                    _ => "the agent is not running, see: systemctl status rootrunner-agent",
                }
            })?;
            Ok(timeout(std::time::Duration::from_secs(10), work(&mut stream))
                .await
                .map_err(|_| "the agent did not answer in time")??)
        })
}

pub(super) fn deploy(project: &str, release: &str, stage: &str) -> Result<()> {
    let stage =
        Stage::parse(stage).ok_or("STAGE must be queued, applying, checking, healthy or failed")?;
    let report = Report {
        project: project.into(),
        release: release.into(),
        stage,
    };
    if !report.valid() {
        return Err(
            "PROJECT and RELEASE: up to 64 of A-Z a-z 0-9 . _ - / + : @, first a letter or digit"
                .into(),
        );
    }
    ask(async |stream| local::deploy(stream, RELEASE, report).await)
}

pub(super) fn status() -> Result<()> {
    let status = ask(async |stream| local::status(stream, RELEASE).await)?;
    let role = if status.editable { "editor" } else { "viewer" };
    println!("RootRunner agent {RELEASE} is running. You are {role}.");
    if let Some(machine) = &status.machine {
        println!("\n{}", describe(machine));
    }
    if status.projects.is_empty() {
        println!("\nNo projects yet. Add them in RootRunner.");
        return Ok(());
    }
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |time| time.as_secs());
    println!("\nProjects:");
    for project in &status.projects {
        println!("  {}", line(project, now));
    }
    Ok(())
}

fn describe(machine: &Machine) -> String {
    const GIB: f64 = (1024 * 1024 * 1024) as f64;
    let gib = |bytes: u64| bytes as f64 / GIB;
    let [one, five, fifteen] = machine.load;
    format!(
        "{}, {}, up {}\n\
         CPU     {:.0}%, {}, load {one:.2} {five:.2} {fifteen:.2}\n\
         Memory  {:.1} of {:.1} GiB\n\
         Disk /  {:.1} of {:.1} GiB",
        machine.hostname,
        machine.os,
        duration(machine.uptime_seconds),
        machine.cpu_percent,
        match machine.cores {
            1 => "1 core".to_owned(),
            cores => format!("{cores} cores"),
        },
        gib(machine.memory_used),
        gib(machine.memory_total),
        gib(machine.disk_used),
        gib(machine.disk_total),
    )
}

fn line(project: &Project, now: u64) -> String {
    let mut text = format!(
        "{}, floor {}, {}, {}: ",
        project.name, project.floor, project.room, project.path
    );
    match &project.active {
        Some(active) => text += &format!("active {active}"),
        None => text += "no healthy release reported",
    }
    if let (Some(release), Some(stage), Some(at)) =
        (&project.release, project.stage, project.changed_at)
    {
        let ago = duration(now.saturating_sub(at));
        text += &format!(", {release} {} {ago} ago", stage.as_str());
    }
    text
}

fn duration(seconds: u64) -> String {
    let (days, hours, minutes) = (seconds / 86400, seconds / 3600 % 24, seconds / 60 % 60);
    match (days, hours, minutes) {
        (0, 0, 0) => format!("{seconds}s"),
        (0, 0, _) => format!("{minutes}m"),
        (0, _, _) => format!("{hours}h {minutes}m"),
        _ => format!("{days}d {hours}h"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn project_line_shows_both_the_working_and_the_failing_release() {
        let mut project = Project {
            name: "demo/api".into(),
            room: "A05".into(),
            floor: 2,
            path: "/srv/api".into(),
            bare: false,
            active: None,
            release: None,
            stage: None,
            changed_at: None,
        };
        assert_eq!(
            line(&project, 0),
            "demo/api, floor 2, A05, /srv/api: no healthy release reported"
        );
        project.active = Some("1.0".into());
        project.release = Some("1.1".into());
        project.stage = Some(Stage::Failed);
        project.changed_at = Some(1000);
        assert_eq!(
            line(&project, 1000 + 7500),
            "demo/api, floor 2, A05, /srv/api: active 1.0, 1.1 failed 2h 5m ago"
        );
        // The clock may have been set back since the report.
        assert!(line(&project, 0).ends_with("failed 0s ago"));
    }
}
