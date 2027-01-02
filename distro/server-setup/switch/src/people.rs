// SPDX-License-Identifier: MPL-2.0

//! The people of this computer, from /etc/passwd and /etc/group.

use crate::Paths;
use std::fs;
use std::path::PathBuf;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Person {
    pub name: String,
    pub uid: u32,
    pub home: PathBuf,
}

/// Everybody with an account of a person.
pub fn all(paths: &Paths) -> Vec<Person> {
    let text = fs::read_to_string(&paths.passwd).unwrap_or_default();
    text.lines()
        .filter_map(|line| {
            let f: Vec<&str> = line.split(':').collect();
            let uid: u32 = f.get(2)?.parse().ok()?;
            let home = PathBuf::from(f.get(5)?);
            ((1000..60000).contains(&uid) && home.is_absolute()).then(|| Person {
                name: f[0].to_string(),
                uid,
                home,
            })
        })
        .collect()
}

/// Who signs in to the web control as an administrator: the same groups as
/// there (distro/admin, auth.DefaultAdminGroups).
pub fn admins(paths: &Paths) -> Vec<String> {
    let groups = fs::read_to_string(&paths.group).unwrap_or_default();
    let members: Vec<&str> = groups
        .lines()
        .filter_map(|l| {
            let f: Vec<&str> = l.split(':').collect();
            (f.len() > 3 && (f[0] == "wheel" || f[0] == "alpha-admin")).then(|| f[3])
        })
        .flat_map(|m| m.split(','))
        .collect();
    all(paths)
        .into_iter()
        .filter(|p| members.contains(&p.name.as_str()))
        .map(|p| p.name)
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn people_and_administrators() {
        let dir = crate::run::tests::folder("people");
        let paths = Paths::below(&dir);
        fs::write(&paths.passwd, "root:x:0:0::/root:/bin/bash\nalpha-admin:x:990:990::/x:/x\nanna:x:1000:1000:Anna:/home/anna:/bin/bash\nviewer:x:1001:1001::/home/viewer:/bin/bash\nbroken\nnobody:x:65534:65534::/:/x\n").unwrap();
        fs::write(
            &paths.group,
            "wheel:x:10:anna\nkinolune:x:980:anna,viewer\n",
        )
        .unwrap();
        assert_eq!(
            all(&paths)
                .iter()
                .map(|p| p.name.as_str())
                .collect::<Vec<_>>(),
            ["anna", "viewer"]
        );
        assert_eq!(admins(&paths), ["anna"]);
        fs::write(&paths.group, "wheel:x:10:\n").unwrap();
        assert!(admins(&paths).is_empty());
    }
}
