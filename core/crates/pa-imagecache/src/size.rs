// SPDX-License-Identifier: MPL-2.0
//! Size variants through provider size URLs.
//!
//! TMDB serves every image in a fixed set of widths
//! (`https://image.tmdb.org/t/p/w342/<file>`), so a grid of posters does not
//! download the `w500` the catalog stores (`pa-catalog`, META-027): the cache
//! asks for the smallest provider width that covers the pixels on screen.
//! It never asks for more than the stored width, which is what the metadata
//! layer chose as the largest useful size. Other URLs (AniList, Shikimori,
//! unknown hosts) are fetched as they are; the app decodes them at display
//! size.
//!
//! The one exception is a picture over the whole width of a big screen
//! (BUG-260): [`screen_size`] names the `original` of a stored `w1280`
//! backdrop, and only [`ImageCache::get_screen`](crate::ImageCache::get_screen)
//! asks for it. The stored URL stays, so libraries need no new scan.

/// Image base of TMDB, with the trailing slash.
pub const TMDB_IMAGE_PREFIX: &str = "https://image.tmdb.org/t/p/";

/// Poster widths TMDB serves (`/configuration`, `poster_sizes`).
const POSTER: &[u32] = &[92, 154, 185, 342, 500, 780];
/// Backdrop widths (`backdrop_sizes`).
const BACKDROP: &[u32] = &[300, 780, 1280];

/// A parsed TMDB image URL.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct TmdbUrl<'a> {
    /// `wNNN` width; `None` for `original` or a size we do not know.
    width: Option<u32>,
    /// `/abc.jpg`.
    file: &'a str,
}

fn parse_tmdb(url: &str) -> Option<TmdbUrl<'_>> {
    let rest = url.strip_prefix(TMDB_IMAGE_PREFIX)?;
    let (size, file) = rest.split_at(rest.find('/')?);
    if file.len() < 2 || file[1..].contains('/') {
        return None;
    }
    let width = size.strip_prefix('w').and_then(|w| w.parse().ok());
    Some(TmdbUrl { width, file })
}

/// Widths we may ask for instead of `stored`, ascending, all `<= stored`.
///
/// The widths of a size family are only valid for that kind of image, so the
/// family is told by the stored width: `w1280` is a backdrop, the poster
/// widths are posters. `w300` is both a backdrop and an episode still width
/// and stays as it is, as do `original` and unknown widths.
fn family(stored: Option<u32>) -> &'static [u32] {
    match stored {
        Some(1280) => BACKDROP,
        Some(300) => &[300],
        Some(w) if POSTER.contains(&w) => {
            let n = POSTER.iter().position(|&p| p == w).unwrap_or(0);
            &POSTER[..=n]
        }
        _ => &[],
    }
}

/// The largest backdrop width with a ready size at TMDB. Above it there is
/// only the original.
pub(crate) const BACKDROP_MAX: u32 = 1280;

/// Widths of the copies the cache makes of an original for smaller screens.
/// A few steps, so resizing a window does not make a copy per step; a wider
/// screen gets the original itself (TMDB takes backdrops up to 3840 px).
pub(crate) const SCREEN_COPIES: &[u32] = &[1920, 2560];

/// What a picture over the whole width of a screen is made from.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScreenSize {
    /// URL of the full size.
    pub original: String,
    /// Widths of the copies wide enough for the screen, ascending. The
    /// first one is made; empty: the original is kept as it is.
    pub copies: &'static [u32],
}

/// The full size behind `url` when a screen `width` physical pixels wide
/// needs more than the ready sizes: a TMDB backdrop (stored as `w1280`) or
/// an `original` (the still of an episode as a season's backdrop). `None`:
/// [`variant_url`] is enough, or there is nothing larger.
pub fn screen_size(url: &str, width: u32) -> Option<ScreenSize> {
    let t = parse_tmdb(url)?;
    let original = format!("{TMDB_IMAGE_PREFIX}original{}", t.file);
    if width <= BACKDROP_MAX || (t.width != Some(BACKDROP_MAX) && original != url) {
        return None;
    }
    let first = SCREEN_COPIES.partition_point(|&w| w < width);
    Some(ScreenSize {
        original,
        copies: &SCREEN_COPIES[first..],
    })
}

/// `url` is an image of TMDB in full size.
pub(crate) fn is_original(url: &str) -> bool {
    url.strip_prefix(TMDB_IMAGE_PREFIX)
        .is_some_and(|rest| rest.starts_with("original/"))
}

fn tmdb_url(width: u32, file: &str) -> String {
    format!("{TMDB_IMAGE_PREFIX}w{width}{file}")
}

/// URL of the variant to download for `width` physical pixels on screen.
///
/// TMDB URLs get the smallest provider width `>= width` that the stored
/// width allows (the stored one when none is large enough); every other URL,
/// and any URL without a `width`, comes back unchanged.
pub fn variant_url(url: &str, width: Option<u32>) -> String {
    let (Some(want), Some(t)) = (width, parse_tmdb(url)) else {
        return url.to_owned();
    };
    let widths = family(t.width);
    match widths.iter().find(|&&w| w >= want).or(widths.last()) {
        Some(&w) => tmdb_url(w, t.file),
        None => url.to_owned(),
    }
}

/// Every variant of `url` the cache may hold, largest first; `url` itself
/// first. Used offline: any cached size beats a placeholder.
pub fn variants(url: &str) -> Vec<String> {
    let mut out = vec![url.to_owned()];
    if let Some(t) = parse_tmdb(url) {
        for &w in family(t.width).iter().rev() {
            let v = tmdb_url(w, t.file);
            if !out.contains(&v) {
                out.push(v);
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    const POSTER_500: &str = "https://image.tmdb.org/t/p/w500/p.jpg";
    const BACKDROP_1280: &str = "https://image.tmdb.org/t/p/w1280/b.jpg";
    const STILL_300: &str = "https://image.tmdb.org/t/p/w300/s.jpg";

    #[test]
    fn poster_picks_smallest_covering_width() {
        assert_eq!(
            variant_url(POSTER_500, Some(300)),
            "https://image.tmdb.org/t/p/w342/p.jpg"
        );
        assert_eq!(
            variant_url(POSTER_500, Some(1)),
            "https://image.tmdb.org/t/p/w92/p.jpg"
        );
        assert_eq!(
            variant_url(POSTER_500, Some(342)),
            "https://image.tmdb.org/t/p/w342/p.jpg"
        );
    }

    #[test]
    fn never_larger_than_stored() {
        assert_eq!(variant_url(POSTER_500, Some(2000)), POSTER_500);
        assert_eq!(variant_url(BACKDROP_1280, Some(4000)), BACKDROP_1280);
    }

    #[test]
    fn backdrop_uses_backdrop_widths() {
        assert_eq!(
            variant_url(BACKDROP_1280, Some(200)),
            "https://image.tmdb.org/t/p/w300/b.jpg"
        );
        assert_eq!(
            variant_url(BACKDROP_1280, Some(700)),
            "https://image.tmdb.org/t/p/w780/b.jpg"
        );
    }

    #[test]
    fn ambiguous_original_and_foreign_urls_are_unchanged() {
        assert_eq!(variant_url(STILL_300, Some(50)), STILL_300);
        let orig = "https://image.tmdb.org/t/p/original/o.jpg";
        assert_eq!(variant_url(orig, Some(100)), orig);
        let anilist = "https://s4.anilist.co/file/anilistcdn/media/anime/cover/large/x.jpg";
        assert_eq!(variant_url(anilist, Some(100)), anilist);
        assert_eq!(variant_url(POSTER_500, None), POSTER_500);
        let nested = "https://image.tmdb.org/t/p/w500/a/b.jpg";
        assert_eq!(variant_url(nested, Some(100)), nested);
    }

    #[test]
    fn only_a_wide_screen_needs_the_original() {
        const ORIGINAL: &str = "https://image.tmdb.org/t/p/original/b.jpg";
        assert_eq!(screen_size(BACKDROP_1280, 1280), None);
        for (width, copies) in [
            (1344, &[1920, 2560][..]),
            (1920, &[1920, 2560]),
            (1984, &[2560]),
            (2560, &[2560]),
            (3840, &[]),
        ] {
            let s = screen_size(BACKDROP_1280, width).unwrap();
            assert_eq!((s.original.as_str(), s.copies), (ORIGINAL, copies));
        }
        assert_eq!(screen_size(ORIGINAL, 3840).unwrap().original, ORIGINAL);
        // Posters, stills and other sources have no larger backdrop.
        for url in [
            POSTER_500,
            STILL_300,
            "https://s4.anilist.co/file/anilistcdn/media/anime/cover/large/x.jpg",
            "https://shikimori.io/system/animes/original/1.jpg",
        ] {
            assert_eq!(screen_size(url, 3840), None, "{url}");
        }
    }

    #[test]
    fn variants_list_all_sizes_largest_first() {
        let v = variants(POSTER_500);
        assert_eq!(v[0], POSTER_500);
        assert_eq!(v.last().unwrap(), "https://image.tmdb.org/t/p/w92/p.jpg");
        assert_eq!(v.len(), 5);
        assert_eq!(variants("https://example.org/x.png").len(), 1);
    }
}
