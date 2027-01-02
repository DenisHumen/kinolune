// SPDX-License-Identifier: MPL-2.0
//! Fallback store: one file encrypted with a key bound to this machine.
//!
//! Used only when the OS has no keychain. Layout of [`SECRETS_FILE`]:
//!
//! ```text
//! magic (8) | salt (16) | nonce (12) | ChaCha20-Poly1305(JSON map)
//! ```
//!
//! The cipher is the one of RFC 8439 (BUG-482). Files of older versions
//! (`PASECv1\n`, `PASECk1\n`: a 24-byte nonce and XChaCha20-Poly1305, which no
//! standards body has adopted) are read and written again in the new form on
//! the first open. Builds for iOS and tvOS never wrote one and cannot read it:
//! what Apple asks about encryption is answered by what is in the binary.
//!
//! The magic says where the key comes from:
//!
//! - `PASECv2\n`, [`open`](EncryptedFileStore::open): the encryption key is
//!   `HKDF-SHA256(salt, KEY_FILE bytes ‖ machine id)`. [`KEY_FILE`] holds 32
//!   random bytes made on first use, next to the secrets; the machine id is
//!   `/etc/machine-id` on Linux and BSD (empty elsewhere and in most
//!   containers).
//! - `PASECk2\n`, [`open_with_key_file`](EncryptedFileStore::open_with_key_file):
//!   the key is `HKDF-SHA256(salt, content of a separate key file)`. The
//!   file lives outside the store directory (a Docker secret, a systemd
//!   credential, `/etc/...`), so a copy of the directory alone opens nothing
//!   (BUG-044). A store made with the key next to it is moved to the separate
//!   key on first open, and the old key file is deleted.
//!
//! Both files are created with mode 0600 on Unix and replaced atomically.
//!
//! This is obfuscation, not a keychain: it keeps secrets out of plain text
//! in backups, sync folders and `grep`, and makes a copied data directory
//! useless on another machine, but any program running as the same user can
//! read the key file. [`open`](crate::open) reports the fallback so the app
//! can warn the user.

use std::collections::BTreeMap;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, PoisonError};

use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{ChaCha20Poly1305, Nonce};
use hkdf::Hkdf;
use sha2::Sha256;
use zeroize::Zeroizing;

use crate::{Backend, Result, SecretError, SecretKey, SecretStore, SecretString};

/// Name of the encrypted secrets file inside the store directory.
pub const SECRETS_FILE: &str = "secrets.enc";
/// Name of the random key file inside the store directory.
pub const KEY_FILE: &str = "secrets.key";

/// Key file next to the secrets, mixed with the machine id.
const MAGIC: &[u8; 8] = b"PASECv2\n";
/// Separate key file (BUG-044).
const MAGIC_EXTERNAL: &[u8; 8] = b"PASECk2\n";
const SALT_LEN: usize = 16;
const NONCE_LEN: usize = 12;
const TAG_LEN: usize = 16;
const KEY_LEN: usize = 32;
const HKDF_INFO: &[u8] = b"kinolune pa-secrets file v2";
const HKDF_INFO_EXTERNAL: &[u8] = b"kinolune pa-secrets file v2 external key";
/// A separate key file shorter than this (after trimming text) is refused.
pub const MIN_KEY_FILE_LEN: usize = 32;

type SecretMap = BTreeMap<String, SecretString>;

/// Secrets in an encrypted file. See the module docs for what it protects
/// against and what not.
pub struct EncryptedFileStore {
    dir: PathBuf,
    magic: &'static [u8; 8],
    salt: [u8; SALT_LEN],
    key: Zeroizing<[u8; KEY_LEN]>,
    map: Mutex<SecretMap>,
    machine_bound: bool,
    migrated: bool,
}

impl EncryptedFileStore {
    /// Opens the store in `dir` (created if missing), reading
    /// [`SECRETS_FILE`] if it exists.
    ///
    /// Fails with [`SecretError::Corrupted`] if the file exists but cannot
    /// be decrypted (damaged, or the key file or machine id changed).
    pub fn open(dir: impl Into<PathBuf>) -> Result<Self> {
        Self::open_with_machine_id(dir, &machine_id())
    }

    /// Like [`open`](Self::open) with an explicit machine id (tests).
    pub fn open_with_machine_id(dir: impl Into<PathBuf>, machine_id: &[u8]) -> Result<Self> {
        let dir = dir.into();
        fs::create_dir_all(&dir)?;
        let existing = read_existing(&dir)?;
        if existing
            .as_ref()
            .is_some_and(|bytes| bytes.starts_with(MAGIC_EXTERNAL) || old::is_external(bytes))
        {
            // Never make a new key file next to a store that has a separate
            // one: the server would fail later anyway, and the stray file
            // would look like the key.
            return Err(SecretError::KeyNeeded);
        }
        let key_file = load_or_create_key_file(&dir.join(KEY_FILE))?;
        let mut renew = false;
        let (salt, map) = match existing {
            Some(bytes) if old::is_beside(&bytes) => {
                renew = true;
                (
                    random_array()?,
                    old::read_beside(&bytes, &key_file, machine_id)?,
                )
            }
            Some(bytes) => {
                let salt = parse_salt(&bytes, MAGIC)?;
                let key = derive_key(&salt, &key_file, machine_id);
                (salt, decrypt(&bytes, &key, MAGIC)?)
            }
            None => (random_array()?, SecretMap::new()),
        };
        let key = derive_key(&salt, &key_file, machine_id);
        let store = Self {
            dir,
            magic: MAGIC,
            salt,
            key,
            map: Mutex::new(map),
            machine_bound: !machine_id.is_empty(),
            migrated: false,
        };
        if renew {
            store.renew();
        }
        Ok(store)
    }

    /// Opens the store in `dir` with the key in `key_file`, a file outside
    /// `dir` (BUG-044): a Docker secret, a systemd credential. The key file
    /// is only read, never created: 32 raw bytes, 64 hex digits, or any
    /// other content of at least [`MIN_KEY_FILE_LEN`] bytes (a passphrase;
    /// surrounding whitespace is ignored).
    ///
    /// A store made by [`open`](Self::open) (key next to the secrets) is
    /// re-encrypted with the separate key, and its old [`KEY_FILE`] is
    /// deleted; [`migrated`](Self::migrated) reports it. A crash in between
    /// leaves a store that the next open finishes.
    ///
    /// Fails with [`SecretError::KeyFile`] when the key file is missing or
    /// unusable, and with [`SecretError::Corrupted`] when it is not the key
    /// of the existing store.
    pub fn open_with_key_file(dir: impl Into<PathBuf>, key_file: &Path) -> Result<Self> {
        Self::open_with_key_file_and_machine_id(dir, key_file, &machine_id())
    }

    /// Like [`open_with_key_file`](Self::open_with_key_file) with an explicit
    /// machine id for the migration of an old store (tests).
    pub fn open_with_key_file_and_machine_id(
        dir: impl Into<PathBuf>,
        key_file: &Path,
        machine_id: &[u8],
    ) -> Result<Self> {
        let dir = dir.into();
        let ikm = read_separate_key(key_file)?;
        fs::create_dir_all(&dir)?;
        let old_key_path = dir.join(KEY_FILE);
        let existing = read_existing(&dir)?;
        let mut migrated = false;
        let mut renew = false;
        let (salt, map) = match existing {
            Some(bytes) if old::is_external(&bytes) => {
                renew = true;
                (random_array()?, old::read_external(&bytes, &ikm)?)
            }
            Some(bytes) if bytes.starts_with(MAGIC_EXTERNAL) => {
                let salt = parse_salt(&bytes, MAGIC_EXTERNAL)?;
                let key = derive_external_key(&salt, &ikm);
                (salt, decrypt(&bytes, &key, MAGIC_EXTERNAL)?)
            }
            Some(bytes) => {
                // A store with the key next to it: open it the old way, then
                // write it again under the separate key.
                let Some(old_key) = read_key_file(&old_key_path)? else {
                    return Err(SecretError::Corrupted);
                };
                let map = if old::is_beside(&bytes) {
                    old::read_beside(&bytes, &old_key, machine_id)?
                } else {
                    let salt = parse_salt(&bytes, MAGIC)?;
                    decrypt(&bytes, &derive_key(&salt, &old_key, machine_id), MAGIC)?
                };
                migrated = true;
                (random_array()?, map)
            }
            None => (random_array()?, SecretMap::new()),
        };
        let store = Self {
            key: derive_external_key(&salt, &ikm),
            dir,
            magic: MAGIC_EXTERNAL,
            salt,
            map: Mutex::new(map),
            machine_bound: false,
            migrated,
        };
        if migrated {
            store.persist(&store.lock())?;
        }
        if renew {
            store.renew();
        }
        // The old key opens nothing any more (or never did): drop it, so a
        // copy of the directory does not look like it carries a key.
        match fs::remove_file(&old_key_path) {
            Err(e) if e.kind() != io::ErrorKind::NotFound => return Err(e.into()),
            _ => {}
        }
        Ok(store)
    }

    /// Whether `dir` holds a secrets file.
    pub fn exists(dir: &Path) -> bool {
        dir.join(SECRETS_FILE).is_file()
    }

    /// Deletes the secrets file and the key file in `dir`. Missing files are
    /// not an error.
    pub fn remove_files(dir: &Path) -> Result<()> {
        for name in [SECRETS_FILE, KEY_FILE] {
            match fs::remove_file(dir.join(name)) {
                Err(e) if e.kind() != io::ErrorKind::NotFound => return Err(e.into()),
                _ => {}
            }
        }
        Ok(())
    }

    /// Keys of all stored secrets, sorted. Keys that are not valid
    /// [`SecretKey`]s (written by a newer core) are skipped.
    pub fn keys(&self) -> Vec<SecretKey> {
        self.lock()
            .keys()
            .filter_map(|k| SecretKey::new(k.as_str()).ok())
            .collect()
    }

    /// Directory of the store.
    pub fn dir(&self) -> &Path {
        &self.dir
    }

    /// Whether the key comes from a separate key file
    /// ([`open_with_key_file`](Self::open_with_key_file)).
    pub fn has_separate_key(&self) -> bool {
        self.magic == MAGIC_EXTERNAL
    }

    /// Whether a copy of the store directory alone cannot open the secrets:
    /// the key is separate, or the key next to the secrets is mixed with a
    /// machine id. `false` in a container without `/etc/machine-id` and with
    /// the key in the data volume — the case BUG-044 warns about.
    pub fn protected_from_copies(&self) -> bool {
        self.has_separate_key() || self.machine_bound
    }

    /// Whether this open moved the store from the key next to it to the
    /// separate key file.
    pub fn migrated(&self) -> bool {
        self.migrated
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, SecretMap> {
        self.map.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Writes a file of an older version again in the form of today. On a
    /// disk that cannot be written now the secrets are read all the same, and
    /// the next change writes them.
    fn renew(&self) {
        let _ = self.persist(&self.lock());
    }

    fn persist(&self, map: &SecretMap) -> Result<()> {
        let plain: BTreeMap<&str, &str> =
            map.iter().map(|(k, v)| (k.as_str(), v.expose())).collect();
        let plain = Zeroizing::new(
            serde_json::to_vec(&plain).map_err(|e| SecretError::Backend(e.to_string()))?,
        );
        let nonce: [u8; NONCE_LEN] = random_array()?;
        let cipher = ChaCha20Poly1305::new_from_slice(self.key.as_ref())
            .map_err(|_| SecretError::Backend("bad key length".into()))?;
        let ciphertext = cipher
            .encrypt(
                &Nonce::from(nonce),
                Payload {
                    msg: &plain,
                    aad: self.magic,
                },
            )
            .map_err(|_| SecretError::Backend("encryption failed".into()))?;
        let mut out =
            Vec::with_capacity(self.magic.len() + SALT_LEN + NONCE_LEN + ciphertext.len());
        out.extend_from_slice(self.magic);
        out.extend_from_slice(&self.salt);
        out.extend_from_slice(&nonce);
        out.extend_from_slice(&ciphertext);
        write_atomic(&self.dir.join(SECRETS_FILE), &out)
    }
}

impl std::fmt::Debug for EncryptedFileStore {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("EncryptedFileStore")
            .field("dir", &self.dir)
            .finish_non_exhaustive()
    }
}

impl SecretStore for EncryptedFileStore {
    fn get(&self, key: &SecretKey) -> Result<Option<SecretString>> {
        Ok(self.lock().get(key.as_str()).cloned())
    }

    fn set(&self, key: &SecretKey, value: &SecretString) -> Result<()> {
        value.check_len()?;
        let mut map = self.lock();
        let previous = map.insert(key.as_str().to_owned(), value.clone());
        if let Err(e) = self.persist(&map) {
            match previous {
                Some(old) => map.insert(key.as_str().to_owned(), old),
                None => map.remove(key.as_str()),
            };
            return Err(e);
        }
        Ok(())
    }

    fn delete(&self, key: &SecretKey) -> Result<bool> {
        let mut map = self.lock();
        let Some(old) = map.remove(key.as_str()) else {
            return Ok(false);
        };
        if let Err(e) = self.persist(&map) {
            map.insert(key.as_str().to_owned(), old);
            return Err(e);
        }
        Ok(true)
    }

    fn backend(&self) -> Backend {
        Backend::EncryptedFile
    }
}

/// One of our files, `PASEC` and a letter for where the key is, with a number
/// above [`MAGIC`]'s: it is whole, and only a newer version can read it.
fn of_newer_version(bytes: &[u8]) -> bool {
    let (ours, number) = (b"PASEC".len(), 6);
    bytes.len() >= MAGIC.len()
        && bytes[..ours] == MAGIC[..ours]
        && bytes[number].is_ascii_digit()
        && bytes[number] > MAGIC[number]
        && bytes[number + 1] == b'\n'
}

fn read_existing(dir: &Path) -> Result<Option<Zeroizing<Vec<u8>>>> {
    match fs::read(dir.join(SECRETS_FILE)) {
        Ok(bytes) if of_newer_version(&bytes) => Err(SecretError::Newer),
        Ok(bytes) => Ok(Some(Zeroizing::new(bytes))),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e.into()),
    }
}

fn parse_salt(bytes: &[u8], magic: &[u8; 8]) -> Result<[u8; SALT_LEN]> {
    if bytes.len() < magic.len() + SALT_LEN + NONCE_LEN + TAG_LEN || &bytes[..magic.len()] != magic
    {
        return Err(SecretError::Corrupted);
    }
    let mut salt = [0; SALT_LEN];
    salt.copy_from_slice(&bytes[magic.len()..magic.len() + SALT_LEN]);
    Ok(salt)
}

fn decrypt(bytes: &[u8], key: &[u8; KEY_LEN], magic: &[u8; 8]) -> Result<SecretMap> {
    let body = &bytes[magic.len() + SALT_LEN..];
    let (nonce, ciphertext) = body.split_at(NONCE_LEN);
    let nonce: [u8; NONCE_LEN] = nonce.try_into().map_err(|_| SecretError::Corrupted)?;
    let cipher = ChaCha20Poly1305::new_from_slice(key).map_err(|_| SecretError::Corrupted)?;
    let plain = cipher
        .decrypt(
            &Nonce::from(nonce),
            Payload {
                msg: ciphertext,
                aad: magic,
            },
        )
        .map_err(|_| SecretError::Corrupted)?;
    secrets_of(&Zeroizing::new(plain))
}

fn secrets_of(plain: &[u8]) -> Result<SecretMap> {
    let map: BTreeMap<String, String> =
        serde_json::from_slice(plain).map_err(|_| SecretError::Corrupted)?;
    Ok(map
        .into_iter()
        .map(|(k, v)| (k, SecretString::new(v)))
        .collect())
}

/// Files of the versions before BUG-482, read only.
#[cfg(not(any(target_os = "ios", target_os = "tvos")))]
mod old {
    use chacha20poly1305::aead::{Aead, KeyInit, Payload};
    use chacha20poly1305::{XChaCha20Poly1305, XNonce};
    use zeroize::Zeroizing;

    use super::{KEY_LEN, SALT_LEN, SecretMap, expand, secrets_of};
    use crate::{Result, SecretError};

    pub const MAGIC: &[u8; 8] = b"PASECv1\n";
    pub const MAGIC_EXTERNAL: &[u8; 8] = b"PASECk1\n";
    pub const NONCE_LEN: usize = 24;
    pub const HKDF_INFO: &[u8] = b"project_alpha pa-secrets file v1";
    pub const HKDF_INFO_EXTERNAL: &[u8] = b"kinolune pa-secrets file v1 external key";

    pub fn is_beside(bytes: &[u8]) -> bool {
        bytes.starts_with(MAGIC)
    }

    pub fn is_external(bytes: &[u8]) -> bool {
        bytes.starts_with(MAGIC_EXTERNAL)
    }

    pub fn read_beside(bytes: &[u8], key_file: &[u8], machine_id: &[u8]) -> Result<SecretMap> {
        read(bytes, MAGIC, |salt| {
            expand(salt, &[key_file, machine_id], HKDF_INFO)
        })
    }

    pub fn read_external(bytes: &[u8], ikm: &[u8]) -> Result<SecretMap> {
        read(bytes, MAGIC_EXTERNAL, |salt| {
            expand(salt, &[ikm], HKDF_INFO_EXTERNAL)
        })
    }

    fn read(
        bytes: &[u8],
        magic: &[u8; 8],
        key: impl Fn(&[u8]) -> Zeroizing<[u8; KEY_LEN]>,
    ) -> Result<SecretMap> {
        let body = &bytes[magic.len()..];
        if body.len() < SALT_LEN + NONCE_LEN {
            return Err(SecretError::Corrupted);
        }
        let (salt, body) = body.split_at(SALT_LEN);
        let (nonce, msg) = body.split_at(NONCE_LEN);
        let nonce: [u8; NONCE_LEN] = nonce.try_into().map_err(|_| SecretError::Corrupted)?;
        let plain = XChaCha20Poly1305::new_from_slice(key(salt).as_ref())
            .map_err(|_| SecretError::Corrupted)?
            .decrypt(&XNonce::from(nonce), Payload { msg, aad: magic })
            .map_err(|_| SecretError::Corrupted)?;
        secrets_of(&Zeroizing::new(plain))
    }
}

/// iOS and tvOS never had such files.
#[cfg(any(target_os = "ios", target_os = "tvos"))]
mod old {
    use super::SecretMap;
    use crate::{Result, SecretError};

    pub fn is_beside(_: &[u8]) -> bool {
        false
    }

    pub fn is_external(_: &[u8]) -> bool {
        false
    }

    pub fn read_beside(_: &[u8], _: &[u8], _: &[u8]) -> Result<SecretMap> {
        Err(SecretError::Corrupted)
    }

    pub fn read_external(_: &[u8], _: &[u8]) -> Result<SecretMap> {
        Err(SecretError::Corrupted)
    }
}

fn derive_key(salt: &[u8], key_file: &[u8], machine_id: &[u8]) -> Zeroizing<[u8; KEY_LEN]> {
    expand(salt, &[key_file, machine_id], HKDF_INFO)
}

fn derive_external_key(salt: &[u8], ikm: &[u8]) -> Zeroizing<[u8; KEY_LEN]> {
    expand(salt, &[ikm], HKDF_INFO_EXTERNAL)
}

/// HKDF-SHA256 over the key material `parts`, one after another.
fn expand(salt: &[u8], parts: &[&[u8]], info: &[u8]) -> Zeroizing<[u8; KEY_LEN]> {
    let mut ikm = Zeroizing::new(Vec::with_capacity(parts.iter().map(|p| p.len()).sum()));
    for part in parts {
        ikm.extend_from_slice(part);
    }
    let mut okm = Zeroizing::new([0u8; KEY_LEN]);
    Hkdf::<Sha256>::new(Some(salt), &ikm)
        .expand(info, okm.as_mut())
        .expect("32 bytes is a valid HKDF-SHA256 output length");
    okm
}

/// The key file next to the secrets, or `None` when there is none.
fn read_key_file(path: &Path) -> Result<Option<Zeroizing<Vec<u8>>>> {
    match File::open(path) {
        Ok(mut file) => {
            let mut bytes = Zeroizing::new(Vec::new());
            file.read_to_end(&mut bytes)?;
            if bytes.len() != KEY_LEN {
                return Err(SecretError::Corrupted);
            }
            Ok(Some(bytes))
        }
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e.into()),
    }
}

fn load_or_create_key_file(path: &Path) -> Result<Zeroizing<Vec<u8>>> {
    if let Some(key) = read_key_file(path)? {
        return Ok(key);
    }
    let key: Zeroizing<[u8; KEY_LEN]> = Zeroizing::new(random_array()?);
    write_atomic(path, key.as_ref())?;
    Ok(Zeroizing::new(key.to_vec()))
}

/// Key material of a separate key file: 32 raw bytes as they are, 64 hex
/// digits decoded, anything else (trimmed) as a passphrase of at least
/// [`MIN_KEY_FILE_LEN`] bytes. Errors name the file, never the content.
fn read_separate_key(path: &Path) -> Result<Zeroizing<Vec<u8>>> {
    let shown = path.display();
    let bytes = Zeroizing::new(fs::read(path).map_err(|e| {
        SecretError::KeyFile(match e.kind() {
            io::ErrorKind::NotFound => format!("{shown} does not exist"),
            io::ErrorKind::PermissionDenied => {
                format!("{shown} is not readable for this user ({e})")
            }
            _ => format!("{shown}: {e}"),
        })
    })?);
    if bytes.len() == KEY_LEN {
        return Ok(bytes);
    }
    let trimmed = bytes.trim_ascii();
    if trimmed.len() == 2 * KEY_LEN && trimmed.iter().all(u8::is_ascii_hexdigit) {
        let mut key = Zeroizing::new(vec![0u8; KEY_LEN]);
        for (i, [hi, lo]) in trimmed.as_chunks::<2>().0.iter().enumerate() {
            key[i] = (hex_digit(*hi) << 4) | hex_digit(*lo);
        }
        return Ok(key);
    }
    if trimmed.len() < MIN_KEY_FILE_LEN {
        return Err(SecretError::KeyFile(format!(
            "{shown} is too short: {} bytes, at least {MIN_KEY_FILE_LEN} \
             (make one with `openssl rand -hex 32`)",
            trimmed.len()
        )));
    }
    Ok(Zeroizing::new(trimmed.to_vec()))
}

fn hex_digit(c: u8) -> u8 {
    match c {
        b'0'..=b'9' => c - b'0',
        b'a'..=b'f' => c - b'a' + 10,
        _ => c - b'A' + 10,
    }
}

/// Writes `tmp`, syncs it and renames it over `path`, mode 0600 on Unix.
fn write_atomic(path: &Path, bytes: &[u8]) -> Result<()> {
    let tmp = path.with_extension("tmp");
    let mut options = OpenOptions::new();
    options.write(true).create(true).truncate(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let result = (|| {
        let mut file = options.open(&tmp)?;
        file.write_all(bytes)?;
        file.sync_all()?;
        drop(file);
        fs::rename(&tmp, path)
    })();
    if result.is_err() {
        let _ = fs::remove_file(&tmp);
    }
    Ok(result?)
}

fn random_array<const N: usize>() -> Result<[u8; N]> {
    let mut buf = [0u8; N];
    getrandom::fill(&mut buf)
        .map_err(|e| SecretError::Backend(format!("no system randomness: {e}")))?;
    Ok(buf)
}

/// Machine id that binds the fallback file to this installation of the OS.
fn machine_id() -> Vec<u8> {
    #[cfg(all(unix, not(target_vendor = "apple"), not(target_os = "android")))]
    for path in ["/etc/machine-id", "/var/lib/dbus/machine-id"] {
        if let Ok(id) = fs::read_to_string(path) {
            let id = id.trim();
            if !id.is_empty() {
                return id.as_bytes().to_vec();
            }
        }
    }
    Vec::new()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key(k: &str) -> SecretKey {
        SecretKey::new(k).unwrap()
    }

    #[test]
    fn round_trip_and_persistence() {
        let tmp = tempfile::tempdir().unwrap();
        let store = EncryptedFileStore::open_with_machine_id(tmp.path(), b"m1").unwrap();
        assert_eq!(store.get(&key("a")).unwrap(), None);
        store.set(&key("a"), &"пароль 1".into()).unwrap();
        store.set(&key("b"), &"token".into()).unwrap();
        store.set(&key("a"), &"пароль 2".into()).unwrap();
        assert!(store.delete(&key("b")).unwrap());
        assert!(!store.delete(&key("b")).unwrap());
        drop(store);

        let store = EncryptedFileStore::open_with_machine_id(tmp.path(), b"m1").unwrap();
        assert_eq!(store.get(&key("a")).unwrap().unwrap().expose(), "пароль 2");
        assert_eq!(store.get(&key("b")).unwrap(), None);
        assert_eq!(store.keys(), vec![key("a")]);
        assert_eq!(store.backend(), Backend::EncryptedFile);
    }

    #[test]
    fn file_does_not_contain_plain_text() {
        let tmp = tempfile::tempdir().unwrap();
        let store = EncryptedFileStore::open_with_machine_id(tmp.path(), b"m1").unwrap();
        store
            .set(&key("source.password:x"), &"VerySecretPassword".into())
            .unwrap();
        let bytes = fs::read(tmp.path().join(SECRETS_FILE)).unwrap();
        let text = String::from_utf8_lossy(&bytes);
        assert!(!text.contains("VerySecretPassword"));
        assert!(!text.contains("source.password"));
    }

    #[test]
    fn other_machine_or_tampering_is_detected() {
        let tmp = tempfile::tempdir().unwrap();
        let store = EncryptedFileStore::open_with_machine_id(tmp.path(), b"m1").unwrap();
        store.set(&key("a"), &"x".into()).unwrap();
        drop(store);
        assert!(matches!(
            EncryptedFileStore::open_with_machine_id(tmp.path(), b"m2"),
            Err(SecretError::Corrupted)
        ));

        let path = tmp.path().join(SECRETS_FILE);
        let mut bytes = fs::read(&path).unwrap();
        let last = bytes.len() - 1;
        bytes[last] ^= 1;
        fs::write(&path, &bytes).unwrap();
        assert!(matches!(
            EncryptedFileStore::open_with_machine_id(tmp.path(), b"m1"),
            Err(SecretError::Corrupted)
        ));

        fs::write(&path, b"garbage").unwrap();
        assert!(matches!(
            EncryptedFileStore::open_with_machine_id(tmp.path(), b"m1"),
            Err(SecretError::Corrupted)
        ));
    }

    #[test]
    fn remove_files() {
        let tmp = tempfile::tempdir().unwrap();
        let store = EncryptedFileStore::open(tmp.path()).unwrap();
        store.set(&key("a"), &"x".into()).unwrap();
        assert!(EncryptedFileStore::exists(tmp.path()));
        EncryptedFileStore::remove_files(tmp.path()).unwrap();
        assert!(!EncryptedFileStore::exists(tmp.path()));
        assert!(!tmp.path().join(KEY_FILE).exists());
        EncryptedFileStore::remove_files(tmp.path()).unwrap();
    }

    /// A key file outside the store directory, as a Docker secret would be.
    fn separate_key(content: &[u8]) -> (tempfile::TempDir, PathBuf) {
        let keys = tempfile::tempdir().unwrap();
        let path = keys.path().join("kinolune-secrets.key");
        fs::write(&path, content).unwrap();
        (keys, path)
    }

    const HEX_KEY: &[u8] = b"00112233445566778899aabbccddeeff00112233445566778899AABBCCDDEEFF\n";

    #[test]
    fn separate_key_round_trip_and_copy_of_the_directory_opens_nothing() {
        let data = tempfile::tempdir().unwrap();
        let (_keys, key_path) = separate_key(HEX_KEY);
        let store = EncryptedFileStore::open_with_key_file(data.path(), &key_path).unwrap();
        assert!(store.has_separate_key() && store.protected_from_copies() && !store.migrated());
        store
            .set(&key("server.auth.signing-key"), &"seed".into())
            .unwrap();
        drop(store);
        assert!(
            !data.path().join(KEY_FILE).exists(),
            "no key next to the secrets"
        );

        // A backup of the data directory alone: the old way finds no key and
        // does not make one.
        let copy = tempfile::tempdir().unwrap();
        fs::copy(
            data.path().join(SECRETS_FILE),
            copy.path().join(SECRETS_FILE),
        )
        .unwrap();
        assert!(matches!(
            EncryptedFileStore::open_with_machine_id(copy.path(), b""),
            Err(SecretError::KeyNeeded)
        ));
        assert!(!copy.path().join(KEY_FILE).exists());
        // Nor does another key open it.
        let (_other, other_key) = separate_key(&[7u8; 32]);
        assert!(matches!(
            EncryptedFileStore::open_with_key_file(copy.path(), &other_key),
            Err(SecretError::Corrupted)
        ));

        // The right key does, on any machine.
        let store = EncryptedFileStore::open_with_key_file_and_machine_id(
            copy.path(),
            &key_path,
            b"another machine",
        )
        .unwrap();
        assert_eq!(
            store
                .get(&key("server.auth.signing-key"))
                .unwrap()
                .unwrap()
                .expose(),
            "seed"
        );
    }

    #[test]
    fn old_store_moves_to_the_separate_key() {
        let data = tempfile::tempdir().unwrap();
        let store = EncryptedFileStore::open_with_machine_id(data.path(), b"").unwrap();
        assert!(
            !store.protected_from_copies(),
            "no machine id, key next to it"
        );
        store.set(&key("a"), &"пароль".into()).unwrap();
        drop(store);
        assert!(data.path().join(KEY_FILE).exists());

        let (_keys, key_path) = separate_key(HEX_KEY);
        let store =
            EncryptedFileStore::open_with_key_file_and_machine_id(data.path(), &key_path, b"")
                .unwrap();
        assert!(store.migrated());
        assert_eq!(store.get(&key("a")).unwrap().unwrap().expose(), "пароль");
        drop(store);
        assert!(!data.path().join(KEY_FILE).exists(), "old key deleted");
        assert!(
            fs::read(data.path().join(SECRETS_FILE))
                .unwrap()
                .starts_with(MAGIC_EXTERNAL)
        );

        let store =
            EncryptedFileStore::open_with_key_file_and_machine_id(data.path(), &key_path, b"")
                .unwrap();
        assert!(!store.migrated());
        assert_eq!(store.get(&key("a")).unwrap().unwrap().expose(), "пароль");
        drop(store);
        // Going back without the key file is refused instead of starting empty.
        assert!(matches!(
            EncryptedFileStore::open_with_machine_id(data.path(), b""),
            Err(SecretError::KeyNeeded)
        ));
    }

    #[test]
    fn migration_with_a_machine_id_and_after_a_crash() {
        let data = tempfile::tempdir().unwrap();
        let store = EncryptedFileStore::open_with_machine_id(data.path(), b"m1").unwrap();
        assert!(store.protected_from_copies());
        store.set(&key("a"), &"x".into()).unwrap();
        drop(store);
        let old_key = fs::read(data.path().join(KEY_FILE)).unwrap();

        let (_keys, key_path) = separate_key(HEX_KEY);
        // Wrong machine id: nothing is touched.
        assert!(matches!(
            EncryptedFileStore::open_with_key_file_and_machine_id(data.path(), &key_path, b"m2"),
            Err(SecretError::Corrupted)
        ));
        assert!(data.path().join(KEY_FILE).exists());
        assert!(
            fs::read(data.path().join(SECRETS_FILE))
                .unwrap()
                .starts_with(MAGIC)
        );

        EncryptedFileStore::open_with_key_file_and_machine_id(data.path(), &key_path, b"m1")
            .unwrap();
        // A crash after writing the new file but before deleting the old key.
        fs::write(data.path().join(KEY_FILE), &old_key).unwrap();
        let store =
            EncryptedFileStore::open_with_key_file_and_machine_id(data.path(), &key_path, b"m1")
                .unwrap();
        assert_eq!(store.get(&key("a")).unwrap().unwrap().expose(), "x");
        assert!(!data.path().join(KEY_FILE).exists());
    }

    #[test]
    fn key_file_formats() {
        let secret = |content: &[u8]| {
            let data = tempfile::tempdir().unwrap();
            let (_keys, path) = separate_key(content);
            let store = EncryptedFileStore::open_with_key_file(data.path(), &path).unwrap();
            store.set(&key("a"), &"x".into()).unwrap();
            fs::read(data.path().join(SECRETS_FILE)).unwrap()
        };
        // Same key as hex with or without a newline, raw bytes, a passphrase.
        let (_k, hex) = separate_key(HEX_KEY);
        let (_k2, hex_plain) = separate_key(HEX_KEY.trim_ascii());
        let data = tempfile::tempdir().unwrap();
        EncryptedFileStore::open_with_key_file(data.path(), &hex)
            .unwrap()
            .set(&key("a"), &"x".into())
            .unwrap();
        assert!(EncryptedFileStore::open_with_key_file(data.path(), &hex_plain).is_ok());
        let mut raw = [0u8; 32];
        raw[31] = b'\n';
        secret(&raw);
        secret(b"  correct horse battery staple, and more words  \n");

        let short = tempfile::tempdir().unwrap();
        let (_k3, short_key) = separate_key(b"hunter2-but-short\n");
        match EncryptedFileStore::open_with_key_file(short.path(), &short_key) {
            Err(SecretError::KeyFile(msg)) => {
                assert!(
                    msg.contains("too short") && !msg.contains("hunter2"),
                    "{msg}"
                );
            }
            other => panic!("{other:?}"),
        }
        let missing = short.path().join("nope.key");
        match EncryptedFileStore::open_with_key_file(short.path(), &missing) {
            Err(SecretError::KeyFile(msg)) => assert!(msg.contains("does not exist"), "{msg}"),
            other => panic!("{other:?}"),
        }
        assert!(!EncryptedFileStore::exists(short.path()));
    }

    /// A file as the versions before BUG-482 wrote it.
    fn old_file(magic: &[u8; 8], ikm: &[&[u8]], info: &[u8], json: &str) -> Vec<u8> {
        use chacha20poly1305::{XChaCha20Poly1305, XNonce};
        let (salt, nonce) = ([5u8; SALT_LEN], [6u8; old::NONCE_LEN]);
        let boxed = XChaCha20Poly1305::new_from_slice(expand(&salt, ikm, info).as_ref())
            .unwrap()
            .encrypt(
                &XNonce::from(nonce),
                Payload {
                    msg: json.as_bytes(),
                    aad: magic,
                },
            )
            .unwrap();
        [&magic[..], &salt, &nonce, &boxed].concat()
    }

    /// BUG-751: «damaged» sent people looking for a fault that is not there.
    #[test]
    fn a_file_of_a_newer_version_is_not_called_damaged() {
        for magic in [b"PASECv3\n", b"PASECk9\n"] {
            let dir = tempfile::tempdir().unwrap();
            let path = dir.path().join(SECRETS_FILE);
            let bytes = [magic.as_slice(), &[7; 100]].concat();
            fs::write(&path, &bytes).unwrap();
            let opened = EncryptedFileStore::open_with_machine_id(dir.path(), b"m1");
            assert!(matches!(opened, Err(SecretError::Newer)));
            assert_eq!(fs::read(&path).unwrap(), bytes, "left as it is");
        }
        assert!(!of_newer_version(MAGIC));
        assert!(!of_newer_version(MAGIC_EXTERNAL));
        assert!(!of_newer_version(old::MAGIC));
        assert!(!of_newer_version(b"PASECv3"));
        assert!(!of_newer_version(b"something else"));
    }

    #[test]
    fn a_file_of_an_older_version_is_read_and_written_anew() {
        let json = r#"{"a":"пароль"}"#;
        let beside = tempfile::tempdir().unwrap();
        let path = beside.path().join(SECRETS_FILE);
        fs::write(beside.path().join(KEY_FILE), [9u8; KEY_LEN]).unwrap();
        let bytes = old_file(old::MAGIC, &[&[9; KEY_LEN], b"m1"], old::HKDF_INFO, json);
        fs::write(&path, &bytes).unwrap();
        // The wrong machine changes nothing.
        assert!(matches!(
            EncryptedFileStore::open_with_machine_id(beside.path(), b"m2"),
            Err(SecretError::Corrupted)
        ));
        assert_eq!(fs::read(&path).unwrap(), bytes);
        for _ in 0..2 {
            let store = EncryptedFileStore::open_with_machine_id(beside.path(), b"m1").unwrap();
            assert_eq!(store.get(&key("a")).unwrap().unwrap().expose(), "пароль");
            assert!(!store.migrated());
            assert!(fs::read(&path).unwrap().starts_with(MAGIC));
        }

        let (_keys, key_path) = separate_key(&[7u8; KEY_LEN]);
        let external = tempfile::tempdir().unwrap();
        let path = external.path().join(SECRETS_FILE);
        fs::write(
            &path,
            old_file(
                old::MAGIC_EXTERNAL,
                &[&[7; KEY_LEN]],
                old::HKDF_INFO_EXTERNAL,
                json,
            ),
        )
        .unwrap();
        // Without the key file it is still refused, not started empty.
        assert!(matches!(
            EncryptedFileStore::open_with_machine_id(external.path(), b""),
            Err(SecretError::KeyNeeded)
        ));
        for _ in 0..2 {
            let store = EncryptedFileStore::open_with_key_file(external.path(), &key_path).unwrap();
            assert_eq!(store.get(&key("a")).unwrap().unwrap().expose(), "пароль");
            assert!(fs::read(&path).unwrap().starts_with(MAGIC_EXTERNAL));
        }

        // An old file with the key beside it goes to the separate key at once.
        fs::write(beside.path().join(KEY_FILE), [9u8; KEY_LEN]).unwrap();
        fs::write(beside.path().join(SECRETS_FILE), &bytes).unwrap();
        let store =
            EncryptedFileStore::open_with_key_file_and_machine_id(beside.path(), &key_path, b"m1")
                .unwrap();
        assert!(store.migrated());
        assert_eq!(store.get(&key("a")).unwrap().unwrap().expose(), "пароль");

        // Cut short: an error, not a panic.
        for magic in [old::MAGIC, old::MAGIC_EXTERNAL, MAGIC, MAGIC_EXTERNAL] {
            let cut = tempfile::tempdir().unwrap();
            fs::write(cut.path().join(SECRETS_FILE), &magic[..]).unwrap();
            assert!(EncryptedFileStore::open_with_machine_id(cut.path(), b"").is_err());
            assert!(EncryptedFileStore::open_with_key_file(cut.path(), &key_path).is_err());
        }
    }

    #[cfg(unix)]
    #[test]
    fn files_are_private() {
        use std::os::unix::fs::PermissionsExt;
        let tmp = tempfile::tempdir().unwrap();
        let store = EncryptedFileStore::open(tmp.path()).unwrap();
        store.set(&key("a"), &"x".into()).unwrap();
        for name in [SECRETS_FILE, KEY_FILE] {
            let mode = fs::metadata(tmp.path().join(name))
                .unwrap()
                .permissions()
                .mode();
            assert_eq!(mode & 0o777, 0o600, "{name}");
        }
    }
}
