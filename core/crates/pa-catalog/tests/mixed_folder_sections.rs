// SPDX-License-Identifier: MPL-2.0
//! LIB-031 end to end: one downloads folder holds a movie, a show with a
//! stray file, fansub anime with a bare-numbered episode, a song and a
//! phone clip, and the user says nothing. Before any provider is asked the
//! catalog already puts each into its section of the menu.

use std::path::Path;

use pa_catalog::{Catalog, ContentKind};
use pa_library::rusqlite::Connection;
use pa_scanner::CancelToken;

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

const MOVIE: &str = "Загрузки/Velandor.2019.1080p.mkv";
const SHOW1: &str = "Загрузки/Kamiro Sel/Kamiro.Sel.S01E01.1080p.mkv";
const SHOW2: &str = "Загрузки/Kamiro Sel/Kamiro.Sel.S01E02.1080p.mkv";
/// Says nothing of its own: the show folder decides.
const STRAY: &str = "Загрузки/Kamiro Sel/Pilot.mkv";
const ANIME1: &str = "Загрузки/Аниме/[Grp] Tubra Nyfen - 01 [1080p][ABCD1234].mkv";
const ANIME2: &str = "Загрузки/Аниме/[Grp] Tubra Nyfen - 02 [1080p][BCDE2345].mkv";
/// A bare `- 03`: anime because of its folder.
const ANIME3: &str = "Загрузки/Аниме/Tubra Nyfen - 03.mkv";
const SONG: &str = "Загрузки/Lanmur - Gricevo.mp3";
const CLIP: &str = "Загрузки/VID_20240612_183000.mp4";

#[test]
fn a_mixed_folder_is_sorted_into_sections_before_any_provider() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    for (i, rel) in [
        MOVIE, SHOW1, SHOW2, STRAY, ANIME1, ANIME2, ANIME3, SONG, CLIP,
    ]
    .iter()
    .enumerate()
    {
        media(&root, rel, u8::try_from(i).unwrap() + 1);
    }
    let db = dir.path().join("library.db");
    let cat = Catalog::open(&db).unwrap();
    let source = cat
        .add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap()
        .id;
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();

    // Content kind (LIB-025): music and own footage leave the videos.
    assert_eq!(
        cat.content_kind(source, SONG).unwrap(),
        Some(ContentKind::Music)
    );
    assert_eq!(
        cat.content_kind(source, CLIP).unwrap(),
        Some(ContentKind::OwnVideo)
    );

    // «Фильмы»: only the movie; the stray file invents no movie «Pilot».
    let movies: Vec<String> = cat.movies().unwrap().into_iter().map(|m| m.title).collect();
    assert_eq!(movies, ["Velandor"]);

    // «Сериалы»: the show (with its stray file) and the anime, as one work
    // each, the bare-numbered episode included.
    let conn = Connection::open(&db).unwrap();
    let work_of = |rel: &str| -> (String, String) {
        conn.query_row(
            "SELECT w.kind, w.title FROM files f
             JOIN matches m ON m.file_id = f.id AND m.state <> 'rejected'
             JOIN works w ON w.id = m.work_id
             WHERE f.source_id = ?1 AND ltrim(f.path, '/') = ?2",
            pa_library::rusqlite::params![source, rel],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap()
    };
    let show = work_of(SHOW1);
    assert_eq!(show.0, "show");
    assert_eq!(work_of(SHOW2), show);
    assert_eq!(work_of(STRAY), show, "the stray file joins the show");
    let anime = work_of(ANIME1);
    assert_eq!(anime.0, "anime");
    assert_eq!(work_of(ANIME2), anime);
    assert_eq!(work_of(ANIME3), anime, "the bare number is the same anime");
    let mut shows: Vec<String> = cat.shows().unwrap().into_iter().map(|s| s.title).collect();
    shows.sort();
    assert_eq!(shows.len(), 2, "{shows:?}");
}
