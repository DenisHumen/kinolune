// SPDX-License-Identifier: MPL-2.0
//! What the channel page needs beyond the generic Helix lists (TWI-036).
//!
//! `GET /channels/followers?broadcaster_id=` answers any user access token:
//! with the broadcaster's own token (or a moderator's with
//! `moderator:read:followers`) it lists the followers, with anyone else's
//! it returns only `total` and an empty `data`. A viewer's sign-in is
//! enough for the number on the «О канале» tab; no extra scope is asked.

use crate::client::{HelixClient, Query};
use crate::error::{Error, Result};

impl HelixClient {
    /// `GET /channels/followers?broadcaster_id=&first=1`: how many accounts
    /// follow the channel. `None` when Twitch left `total` out.
    pub async fn get_channel_followers_total(&self, broadcaster_id: &str) -> Result<Option<u64>> {
        if broadcaster_id.is_empty() {
            return Err(Error::InvalidArgument(
                "channels/followers: broadcaster_id is empty",
            ));
        }
        let query: Query = vec![
            ("broadcaster_id", broadcaster_id.to_owned()),
            ("first", "1".to_owned()),
        ];
        let env = self
            .get_opt::<Vec<serde_json::Value>>("channels/followers", query, false)
            .await?
            .ok_or_else(|| Error::Decode("empty response".to_owned()))?;
        Ok(env.total())
    }
}

/// Unix milliseconds as the RFC 3339 UTC time Helix takes in `started_at`
/// and `ended_at` (`2026-11-25T18:00:00Z`, whole seconds).
///
/// ```
/// assert_eq!(pa_twitch::format_rfc3339_ms(0), "1970-01-01T00:00:00Z");
/// assert_eq!(
///     pa_twitch::format_rfc3339_ms(1_795_543_200_999),
///     "2026-11-24T18:00:00Z"
/// );
/// let t = "2028-02-29T23:59:59Z";
/// assert_eq!(
///     pa_twitch::format_rfc3339_ms(pa_twitch::parse_rfc3339_ms(t).unwrap()),
///     t
/// );
/// ```
#[must_use]
pub fn format_rfc3339_ms(ms: i64) -> String {
    let secs = ms.div_euclid(1000);
    let days = secs.div_euclid(86_400);
    let rem = secs.rem_euclid(86_400);
    // Days since 1970-01-01 to a civil date (Howard Hinnant's algorithm).
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = yoe + era * 400 + i64::from(month <= 2);
    format!(
        "{year:04}-{month:02}-{day:02}T{:02}:{:02}:{:02}Z",
        rem / 3600,
        rem % 3600 / 60,
        rem % 60
    )
}
