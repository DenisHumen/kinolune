// SPDX-License-Identifier: MPL-2.0
//! Twitch's clock as its answers tell it (TWI-053): the clock of the device
//! may be wrong, and what is deleted from the chat history is counted in
//! Twitch's time.

use std::sync::atomic::{AtomicI64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

/// How far Twitch is ahead of the device; [`i64::MIN`]: no answer yet.
static AHEAD_MS: AtomicI64 = AtomicI64::new(i64::MIN);

/// How far Twitch's clock is ahead of this device's, by the last answer in
/// this run of the app; `None`: there was none.
pub fn server_ahead_ms() -> Option<i64> {
    Some(AHEAD_MS.load(Ordering::Acquire)).filter(|ms| *ms != i64::MIN)
}

/// Takes the time out of an answer to `url`.
#[cfg_attr(not(feature = "reqwest"), allow(dead_code))]
pub(crate) fn note(url: &str, headers: &[(String, String)]) {
    if let Some(ahead) = ahead(url, headers, SystemTime::now()) {
        AHEAD_MS.store(ahead, Ordering::Release);
    }
}

/// Only Twitch itself is asked, and no copy out of a cache (`Age`).
#[cfg_attr(not(feature = "reqwest"), allow(dead_code))]
fn ahead(url: &str, headers: &[(String, String)], now: SystemTime) -> Option<i64> {
    let get = |name: &str| {
        headers
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case(name))
            .map(|(_, v)| v.as_str())
    };
    let host = url
        .strip_prefix("https://")?
        .split(['/', '?', ':'])
        .next()?;
    if !(host == "twitch.tv" || host.ends_with(".twitch.tv")) || get("age").is_some() {
        return None;
    }
    // Whole seconds, rounded down.
    let server = ms(httpdate::parse_http_date(get("date")?).ok()?)? + 1000;
    Some(server - ms(now)?)
}

fn ms(t: SystemTime) -> Option<i64> {
    i64::try_from(t.duration_since(UNIX_EPOCH).ok()?.as_millis()).ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    #[test]
    fn the_date_of_twitch_and_of_nobody_else() {
        let date = |v: &str| vec![("Date".to_owned(), v.to_owned())];
        let at = "Tue, 15 Nov 1994 08:12:31 GMT";
        let real = UNIX_EPOCH + Duration::from_secs(784_887_151);
        let day = Duration::from_secs(24 * 60 * 60);
        let helix = "https://api.twitch.tv/helix/users?id=1";
        assert_eq!(ahead(helix, &date(at), real), Some(1000));
        assert_eq!(
            ahead(helix, &date(at), real + day),
            Some(1000 - 86_400_000),
            "a clock that is a day ahead"
        );
        assert_eq!(ahead(helix, &date("soon"), real), None);
        assert_eq!(ahead(helix, &[], real), None);
        for other in [
            "https://7tv.io/v3",
            "https://nottwitch.tv/",
            "https://twitch.tv.example/",
            "http://api.twitch.tv/",
        ] {
            assert_eq!(ahead(other, &date(at), real), None, "{other}");
        }
        let mut cached = date(at);
        cached.push(("age".into(), "3600".into()));
        assert_eq!(ahead(helix, &cached, real), None);
    }
}
