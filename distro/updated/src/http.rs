// SPDX-License-Identifier: MPL-2.0

//! What the two HTTP clients of the agent share.

use std::error::Error;
use std::io;

/// Reads at most `limit` bytes of an answer; the rest is not looked at.
pub async fn read_limited(mut answer: reqwest::Response, limit: usize) -> reqwest::Result<Vec<u8>> {
    let mut body = Vec::new();
    while body.len() < limit
        && let Some(chunk) = answer.chunk().await?
    {
        body.extend_from_slice(&chunk);
    }
    body.truncate(limit);
    Ok(body)
}

/// The error with everything behind it: reqwest itself says only "error
/// sending request".
pub fn explain(e: &reqwest::Error) -> String {
    causes(e)
        .iter()
        .map(ToString::to_string)
        .collect::<Vec<_>>()
        .join(": ")
}

/// The chain of causes. An `io::Error` hides the error it wraps from
/// `source()`, so that one is shown as well.
pub fn causes<'a>(e: &'a (dyn Error + 'static)) -> Vec<&'a (dyn Error + 'static)> {
    let mut chain = vec![e];
    let mut last = e;
    loop {
        let wrapped = last
            .downcast_ref::<io::Error>()
            .and_then(io::Error::get_ref);
        let next = match wrapped {
            Some(wrapped) => wrapped as &(dyn Error + 'static),
            None => match last.source() {
                Some(source) => source,
                None => return chain,
            },
        };
        chain.push(next);
        last = next;
    }
}

/// BUG-116: rustls deprecated its ring provider (no post-quantum key
/// exchange); the whole project keeps it until aws-lc-rs builds everywhere.
#[allow(deprecated)]
pub fn ring_provider() -> rustls::crypto::CryptoProvider {
    rustls::crypto::ring::default_provider()
}
