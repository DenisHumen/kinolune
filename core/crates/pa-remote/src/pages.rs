// SPDX-License-Identifier: MPL-2.0
//! Listings of a library that are kept between two looks (SRV-032): the
//! server marks each page with its `ETag`, and a page that did not change
//! since the last look is not sent again. With 5000 films an evening's
//! rescans then cost a few hundred bytes instead of megabytes, which counts
//! on a mobile connection.
//!
//! The bounds of a page stay (`until`): a film taken away in the middle
//! changes its own page only. A server before API 1.24 has no `ETag`; its
//! pages are read as before.

use std::collections::HashMap;
use std::io::Read as _;
use std::sync::{Arc, Mutex, PoisonError};

use reqwest::StatusCode;
use reqwest::header::{ACCEPT_ENCODING, CONTENT_ENCODING, ETAG, IF_NONE_MATCH};
use serde::de::DeserializeOwned;

use crate::client::{Client, MAX_JSON, read_body, status_error};
use crate::{Error, Result};

/// Entries asked for in one request.
const PAGE: u64 = 500;

/// One page as the server sent it.
#[derive(Debug, Clone)]
struct Page {
    /// Entries with an id above this one.
    after: i64,
    next: Option<i64>,
    etag: String,
    body: Arc<[u8]>,
}

/// The last whole look at each listing, by its path.
#[derive(Debug, Default)]
pub(crate) struct Pages(Mutex<HashMap<String, Vec<Page>>>);

impl Pages {
    fn of(&self, path: &str) -> Vec<Page> {
        let all = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        all.get(path).cloned().unwrap_or_default()
    }

    fn keep(&self, path: &str, pages: Vec<Page>) {
        let mut all = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        if pages.is_empty() {
            all.remove(path);
        } else {
            all.insert(path.to_owned(), pages);
        }
    }
}

fn unpack(body: Vec<u8>) -> Result<Vec<u8>> {
    let mut out = Vec::new();
    flate2::read::GzDecoder::new(body.as_slice())
        .take(MAX_JSON + 1)
        .read_to_end(&mut out)
        .map_err(|e| Error::Decode(e.to_string()))?;
    if out.len() as u64 > MAX_JSON {
        return Err(Error::Decode("response is too large".into()));
    }
    Ok(out)
}

fn decode<T: DeserializeOwned>(body: &[u8]) -> Result<T> {
    serde_json::from_slice(body).map_err(|e| Error::Decode(e.to_string()))
}

impl Client {
    /// Every page of the listing at `path`, in order; `next` tells where a
    /// page ends.
    pub(crate) fn listing<T: DeserializeOwned>(
        &self,
        path: &str,
        next: impl Fn(&T) -> Option<i64>,
    ) -> Result<Vec<T>> {
        let old = self.pages.of(path);
        let (mut out, mut kept) = (Vec::new(), Vec::new());
        let mut after = 0;
        loop {
            let had = old.iter().find(|p| p.after == after);
            let mut url = self.url(&format!("{path}?after={after}&limit={PAGE}"));
            if let Some(until) = had.and_then(|p| p.next) {
                url.push_str(&format!("&until={until}"));
            }
            let response = self.send(&|h| {
                let request = h.get(&url).header(ACCEPT_ENCODING, "gzip");
                match had {
                    Some(p) => request.header(IF_NONE_MATCH, &p.etag),
                    None => request,
                }
            })?;
            let page =
                if let Some(p) = had.filter(|_| response.status() == StatusCode::NOT_MODIFIED) {
                    kept.push(p.clone());
                    decode::<T>(&p.body)?
                } else {
                    if !response.status().is_success() {
                        return Err(status_error(response));
                    }
                    let text = |name| {
                        let value = response.headers().get(name)?;
                        value.to_str().ok().map(str::to_owned)
                    };
                    let (etag, packed) = (text(ETAG), text(CONTENT_ENCODING));
                    let mut body = read_body(response, MAX_JSON)?;
                    if packed.is_some_and(|p| p.eq_ignore_ascii_case("gzip")) {
                        body = unpack(body)?;
                    }
                    let page = decode::<T>(&body)?;
                    if let Some(etag) = etag {
                        kept.push(Page {
                            after,
                            next: next(&page),
                            etag,
                            body: body.into(),
                        });
                    }
                    page
                };
            let end = next(&page);
            out.push(page);
            match end {
                Some(n) if n > after => after = n,
                _ => break,
            }
        }
        self.pages.keep(path, kept);
        Ok(out)
    }
}
