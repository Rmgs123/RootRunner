use std::{
    collections::BTreeMap,
    fs::{self, File},
    io::{self, Read, Write},
    os::unix::fs::{MetadataExt, OpenOptionsExt},
    path::Path,
};

use rootrunner_core::agent::{Access, Grant};
use rustix::process::geteuid;
use serde::{Deserialize, Serialize};

use super::Result;

type Policy = BTreeMap<u32, Grant>;

#[derive(Default, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct List {
    editors: Vec<u32>,
    viewers: Vec<u32>,
}

fn read(path: &Path) -> Result<List> {
    const LIMIT: u64 = 64 * 1024;
    let meta = path.symlink_metadata()?;
    if !meta.is_file() || meta.uid() != geteuid().as_raw() || meta.mode() & 0o7777 != 0o600 {
        return Err("expected private policy file".into());
    }
    let mut data = Vec::new();
    File::open(path)?.take(LIMIT + 1).read_to_end(&mut data)?;
    if data.len() as u64 > LIMIT {
        return Err("policy too large".into());
    }
    Ok(serde_json::from_slice(&data)?)
}

/// Changes one user, None removes them, and keeps every other line of the list.
pub(super) fn grant(path: &Path, uid: u32, access: Option<Access>) -> Result<()> {
    let mut list = match path.symlink_metadata() {
        Err(error) if error.kind() == io::ErrorKind::NotFound => List::default(),
        _ => read(path)?,
    };
    for (users, role) in [
        (&mut list.editors, Access::EditLayout),
        (&mut list.viewers, Access::View),
    ] {
        users.retain(|user| *user != uid);
        if access == Some(role) {
            users.push(uid);
        }
    }
    let next = path.with_extension("new");
    let _ = fs::remove_file(&next);
    let mut file = File::options()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&next)?;
    file.write_all(&serde_json::to_vec(&list)?)?;
    file.sync_all()?;
    fs::rename(&next, path)?;
    Ok(())
}

/// One line per user, for the installer.
pub(super) fn print(path: &Path) -> Result<()> {
    let list = read(path)?;
    for (users, role) in [(list.editors, "editor"), (list.viewers, "viewer")] {
        for uid in users {
            println!("{uid} {role}");
        }
    }
    Ok(())
}

pub(super) fn load(path: &Path) -> Result<Policy> {
    let list = read(path)?;
    let mut grants = Policy::new();
    for (users, access) in [
        (list.editors, Access::EditLayout),
        (list.viewers, Access::View),
    ] {
        for uid in users {
            if grants.insert(uid, Grant::new(uid, access)).is_some() {
                return Err("duplicate policy entry".into());
            }
        }
    }
    Ok(grants)
}

pub(super) fn replace(current: &mut Policy, mut next: Policy) {
    for (&uid, grant) in current.iter() {
        match next.get_mut(&uid) {
            Some(new) if new.access() == grant.access() => *new = grant.clone(),
            _ => grant.revoke(),
        }
    }
    *current = next;
}
