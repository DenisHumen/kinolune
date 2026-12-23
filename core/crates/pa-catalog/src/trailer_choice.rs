// SPDX-License-Identifier: MPL-2.0
//! The internet trailer picked for a title, kept in the library (UI-074):
//! its page shows the trailer's frame at once, without asking TMDB again.
//! The row goes with the title.

use pa_library::rusqlite::{OptionalExtension, params};

use crate::{Catalog, Error, ItemRef};

/// A pick older than this is asked for again in the background.
pub const FOUND_FRESH_MS: i64 = 30 * 24 * 60 * 60 * 1000;
/// "TMDB has none" is asked again sooner: new titles get trailers.
pub const NONE_FRESH_MS: i64 = 3 * 24 * 60 * 60 * 1000;

/// A video that did not play embedded is tried again after this long.
pub const REFUSED_MS: i64 = 30 * 24 * 60 * 60 * 1000;

/// A video at its site.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StoredTrailer {
    /// `youtube` or `vimeo`.
    pub site: String,
    pub video_key: String,
    pub name: String,
    /// ISO 639-1, if known.
    pub language: Option<String>,
    /// `trailer`, `teaser` or `clip`.
    pub video_type: String,
}

/// What is stored for a title.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrailerChoice {
    /// `None`: TMDB had no suitable video.
    pub trailer: Option<StoredTrailer>,
    /// Not due for another look.
    pub fresh: bool,
}

/// A title whose trailer is to be picked.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrailerDue {
    pub item: ItemRef,
    pub tmdb_id: u64,
    /// TMDB `movie` or `tv`.
    pub kind: String,
    pub original_language: Option<String>,
}

fn work_of(item: ItemRef) -> Option<i64> {
    match item {
        ItemRef::Movie(id) | ItemRef::Show(id) => Some(id),
        ItemRef::Episode(_) | ItemRef::Track(_) => None,
    }
}

impl Catalog {
    /// UI-036: the site does not play this video in its embedded player
    /// (removed, private, embedding forbidden): no title picks it for
    /// [`REFUSED_MS`].
    pub fn refuse_trailer(&self, site: &str, video_key: &str) -> Result<(), Error> {
        let now = crate::now_ms();
        let conn = self.lock();
        conn.execute(
            "DELETE FROM trailer_refused WHERE refused_at_ms NOT BETWEEN ?1 AND ?2",
            [now - REFUSED_MS, now],
        )?;
        conn.execute(
            "INSERT OR REPLACE INTO trailer_refused (site, video_key, refused_at_ms)
             VALUES (?1, ?2, ?3)",
            params![site, video_key, now],
        )?;
        Ok(())
    }

    /// Whether [`Catalog::refuse_trailer`] was told of the video lately.
    pub fn is_trailer_refused(&self, site: &str, video_key: &str) -> Result<bool, Error> {
        Ok(self
            .lock()
            .prepare_cached(
                "SELECT 1 FROM trailer_refused
                 WHERE site = ?1 AND video_key = ?2 AND refused_at_ms > ?3",
            )?
            .exists(params![site, video_key, crate::now_ms() - REFUSED_MS])?)
    }

    /// The stored pick of `item` for `languages` and the title `tmdb_id`;
    /// none if its video was refused since.
    pub fn trailer_choice(
        &self,
        item: ItemRef,
        languages: &str,
        tmdb_id: u64,
    ) -> Result<Option<TrailerChoice>, Error> {
        let Some(work) = work_of(item) else {
            return Ok(None);
        };
        let now = crate::now_ms();
        let conn = self.lock();
        Ok(conn
            .query_row(
                "SELECT site, video_key, name, lang, video_type, checked_at_ms
                 FROM trailer_choice
                 WHERE work_id = ?1 AND languages = ?2 AND tmdb_id = ?3
                   AND NOT EXISTS (
                     SELECT 1 FROM trailer_refused r
                     WHERE r.site = trailer_choice.site
                       AND r.video_key = trailer_choice.video_key
                       AND r.refused_at_ms > ?4)",
                params![work, languages, tmdb_id as i64, now - REFUSED_MS],
                |r| {
                    let site: String = r.get(0)?;
                    let lang: String = r.get(3)?;
                    let age = now.saturating_sub(r.get::<_, i64>(5)?);
                    let max = if site.is_empty() {
                        NONE_FRESH_MS
                    } else {
                        FOUND_FRESH_MS
                    };
                    Ok(TrailerChoice {
                        // A clock set back makes a row "from the future".
                        fresh: (0..max).contains(&age),
                        trailer: if site.is_empty() {
                            None
                        } else {
                            Some(StoredTrailer {
                                site,
                                video_key: r.get(1)?,
                                name: r.get(2)?,
                                language: Some(lang).filter(|l| !l.is_empty()),
                                video_type: r.get(4)?,
                            })
                        },
                    })
                },
            )
            .optional()?)
    }

    /// Stores the pick; a title that is gone meanwhile is skipped.
    pub fn save_trailer_choice(
        &self,
        item: ItemRef,
        languages: &str,
        tmdb_id: u64,
        trailer: Option<&StoredTrailer>,
    ) -> Result<(), Error> {
        let Some(work) = work_of(item) else {
            return Ok(());
        };
        let t = trailer;
        self.lock().execute(
            "INSERT OR REPLACE INTO trailer_choice
                 (work_id, languages, tmdb_id, site, video_key, name, lang,
                  video_type, checked_at_ms)
             SELECT id, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9 FROM works WHERE id = ?1",
            params![
                work,
                languages,
                tmdb_id as i64,
                t.map_or("", |t| &t.site),
                t.map_or("", |t| &t.video_key),
                t.map_or("", |t| &t.name),
                t.and_then(|t| t.language.as_deref()).unwrap_or(""),
                t.map_or("", |t| &t.video_type),
                crate::now_ms(),
            ],
        )?;
        Ok(())
    }

    /// Titles known to TMDB, newest first, for which `due` says their pick
    /// is missing or old; at most `limit`. `languages_of` gives the
    /// languages for the title's original one.
    pub fn trailers_due(
        &self,
        languages_of: impl Fn(Option<&str>) -> String,
        limit: usize,
    ) -> Result<Vec<TrailerDue>, Error> {
        let all: Vec<TrailerDue> = {
            let conn = self.lock();
            let mut stmt = conn.prepare_cached(
                "SELECT w.id, e.ext_kind, e.ext_id, w.original_lang
                 FROM works w JOIN external_ids e
                   ON e.work_id = w.id AND e.provider = 'tmdb'
                 WHERE e.ext_kind IN ('movie', 'tv')
                 ORDER BY w.id DESC",
            )?;
            let rows = stmt.query_map([], |r| {
                Ok((
                    r.get::<_, i64>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, String>(2)?,
                    r.get::<_, Option<String>>(3)?,
                ))
            })?;
            let mut all = Vec::new();
            for row in rows {
                let (id, kind, ext, original) = row?;
                let Ok(tmdb_id) = ext.trim().parse() else {
                    continue;
                };
                all.push(TrailerDue {
                    item: if kind == "movie" {
                        ItemRef::Movie(id)
                    } else {
                        ItemRef::Show(id)
                    },
                    tmdb_id,
                    kind,
                    original_language: original
                        .map(|l| l.trim().to_owned())
                        .filter(|l| !l.is_empty()),
                });
            }
            all
        };
        let mut due = Vec::new();
        for t in all {
            if due.len() >= limit {
                break;
            }
            let languages = languages_of(t.original_language.as_deref());
            let known = self.trailer_choice(t.item, &languages, t.tmdb_id)?;
            if !known.is_some_and(|c| c.fresh) {
                due.push(t);
            }
        }
        Ok(due)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn catalog() -> (tempfile::TempDir, Catalog) {
        let dir = tempfile::tempdir().unwrap();
        let c = Catalog::open(dir.path().join("l.db")).unwrap();
        c.lock()
            .execute_batch(
                "INSERT INTO works (id, kind, title, original_lang, created_at_ms, updated_at_ms)
                     VALUES (1, 'movie', 'A', 'ja', 1, 1), (2, 'show', 'B', NULL, 1, 1);
                 INSERT INTO external_ids (work_id, provider, ext_kind, ext_id)
                     VALUES (1, 'tmdb', 'movie', '11'), (2, 'tmdb', 'tv', '22');",
            )
            .unwrap();
        (dir, c)
    }

    fn video() -> StoredTrailer {
        StoredTrailer {
            site: "youtube".into(),
            video_key: "vKQi3bBA1y8".into(),
            name: "Trailer".into(),
            language: Some("en".into()),
            video_type: "trailer".into(),
        }
    }

    #[test]
    fn kept_per_language_and_match_and_gone_with_the_title() {
        let (_dir, c) = catalog();
        let item = ItemRef::Movie(1);
        assert_eq!(c.trailer_choice(item, "ru,ja", 11).unwrap(), None);
        c.save_trailer_choice(item, "ru,ja", 11, Some(&video()))
            .unwrap();
        let got = c.trailer_choice(item, "ru,ja", 11).unwrap().unwrap();
        assert_eq!(got.trailer, Some(video()));
        assert!(got.fresh);
        assert_eq!(c.trailer_choice(item, "en", 11).unwrap(), None);
        assert_eq!(c.trailer_choice(item, "ru,ja", 12).unwrap(), None);
        c.lock()
            .execute("DELETE FROM works WHERE id = 1", [])
            .unwrap();
        let rows: i64 = c
            .lock()
            .query_row("SELECT count(*) FROM trailer_choice", [], |r| r.get(0))
            .unwrap();
        assert_eq!(rows, 0);
        // The answer may come after the title was deleted.
        c.save_trailer_choice(item, "ru,ja", 11, None).unwrap();
    }

    #[test]
    fn a_refused_video_is_picked_again_only_after_a_while() {
        let (_dir, c) = catalog();
        let item = ItemRef::Movie(1);
        c.save_trailer_choice(item, "ru,ja", 11, Some(&video()))
            .unwrap();
        c.refuse_trailer("youtube", &video().video_key).unwrap();
        assert!(
            c.is_trailer_refused("youtube", &video().video_key)
                .unwrap()
        );
        assert_eq!(c.trailer_choice(item, "ru,ja", 11).unwrap(), None);
        let langs = |_: Option<&str>| "ru,ja".to_owned();
        assert!(
            c.trailers_due(langs, 10)
                .unwrap()
                .iter()
                .any(|d| d.item == item)
        );
        c.lock()
            .execute(
                "UPDATE trailer_refused SET refused_at_ms = refused_at_ms - ?1",
                [REFUSED_MS],
            )
            .unwrap();
        assert!(c.trailer_choice(item, "ru,ja", 11).unwrap().is_some());
        // The old rows go with the next one.
        c.refuse_trailer("vimeo", "1").unwrap();
        let rows: i64 = c
            .lock()
            .query_row("SELECT count(*) FROM trailer_refused", [], |r| r.get(0))
            .unwrap();
        assert_eq!(rows, 1);
    }

    #[test]
    fn due_until_stored_and_again_when_old() {
        let (_dir, c) = catalog();
        let langs = |o: Option<&str>| format!("ru,{}", o.unwrap_or("en"));
        let due = c.trailers_due(langs, 10).unwrap();
        assert_eq!(due.len(), 2);
        assert_eq!(due[0].item, ItemRef::Show(2));
        assert_eq!(c.trailers_due(langs, 1).unwrap().len(), 1);
        c.save_trailer_choice(ItemRef::Show(2), "ru,en", 22, None)
            .unwrap();
        c.save_trailer_choice(ItemRef::Movie(1), "ru,ja", 11, Some(&video()))
            .unwrap();
        assert!(c.trailers_due(langs, 10).unwrap().is_empty());
        let old = crate::now_ms() - NONE_FRESH_MS - 1;
        c.lock()
            .execute("UPDATE trailer_choice SET checked_at_ms = ?1", [old])
            .unwrap();
        let due = c.trailers_due(langs, 10).unwrap();
        assert_eq!(due.len(), 1, "a found one is trusted longer");
        assert_eq!(due[0].item, ItemRef::Show(2));
    }
}
