// SPDX-License-Identifier: MPL-2.0
//! Errors of the secret stores.
//!
//! No variant carries a secret value: messages end up in logs.

use std::io;

/// Error of a secret store.
#[derive(Debug, thiserror::Error)]
#[non_exhaustive]
pub enum SecretError {
    /// The key is empty, too long or has characters outside
    /// `[A-Za-z0-9._:@-]`.
    #[error("invalid secret key {0:?}")]
    InvalidKey(String),
    /// The value is longer than [`MAX_SECRET_LEN`](crate::MAX_SECRET_LEN).
    #[error("secret value is too large: {len} bytes, at most {max}")]
    TooLarge {
        /// Length of the rejected value in bytes.
        len: usize,
        /// Allowed maximum.
        max: usize,
    },
    /// No secure storage on this device (no keychain service, no platform
    /// callback) and the fallback is not allowed.
    #[error("no secret storage is available: {0}")]
    Unavailable(String),
    /// The storage exists but is locked or access was denied (the user
    /// cancelled an unlock prompt, the keyring is locked).
    #[error("secret storage is locked or access was denied: {0}")]
    Locked(String),
    /// The storage did not answer in time: a Secret Service daemon that
    /// hangs, an unlock prompt nobody can see. The call may still finish in
    /// the background; the store refuses further calls until it does.
    #[error("secret storage did not answer: {0}")]
    Timeout(String),
    /// The storage failed (D-Bus error, Keychain error code, …).
    #[error("secret storage failed: {0}")]
    Backend(String),
    /// The encrypted fallback file cannot be decrypted: it is damaged or was
    /// made on another machine.
    #[error("the encrypted secrets file is damaged or belongs to another machine")]
    Corrupted,
    /// The encrypted file has a format this version does not know: a newer
    /// one wrote it (an update that was undone without its data, BUG-751).
    /// The file is whole.
    #[error(
        "the secrets file was written by a newer version of Kinolune: install that version again, \
         or bring back a copy of the data from before the update"
    )]
    Newer,
    /// The secrets file is encrypted with a separate key file (a Docker
    /// secret, a file outside the data directory), and no key file was given.
    #[error("the secrets file is encrypted with a separate key file, which was not given")]
    KeyNeeded,
    /// The separate key file cannot be used: missing, unreadable or too
    /// short. The message names the file, never its content.
    #[error("secrets key file: {0}")]
    KeyFile(String),
    /// Reading or writing the fallback file failed.
    #[error("secrets file I/O error: {0}")]
    Io(#[from] io::Error),
}
