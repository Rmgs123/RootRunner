//! Account names for people to read. The access list and all checks use numbers.
use std::fs;

/// The agent is a static program and cannot ask name services such as LDAP.
/// People from there appear by their number.
pub(super) fn name(uid: u32) -> Option<String> {
    find(&fs::read_to_string("/etc/passwd").ok()?, uid)
}

fn find(list: &str, uid: u32) -> Option<String> {
    list.lines().find_map(|line| {
        let mut fields = line.split(':');
        let name = fields.next()?;
        (fields.nth(1)?.parse() == Ok(uid)).then(|| name.to_owned())
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_name_is_found_by_number_and_damaged_lines_are_skipped() {
        let list = "root:x:0:0::/root:/bin/sh\nbroken\nx:y\ndemo:x:1001:1001:Demo,,,:/home/demo:/bin/bash\n";
        assert_eq!(find(list, 0).as_deref(), Some("root"));
        assert_eq!(find(list, 1001).as_deref(), Some("demo"));
        assert_eq!(find(list, 1), None);
    }
}
