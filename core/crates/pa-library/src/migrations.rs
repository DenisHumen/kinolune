// SPDX-License-Identifier: MPL-2.0
//! Embedded migrations from `migrations/`.
//!
//! Files are named `YYYYMMDDHHMM_<ID>_<slug>.sql` (core/AGENTS.md). The
//! timestamp is the migration version, so branches merged in any order get a
//! total order without renumbering. The runner lives in `lib.rs` (ADR-0016,
//! amended by LIB-016). A test checks that every file in the directory is
//! listed here.

/// One embedded migration file.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MigrationFile {
    /// File name without `.sql`.
    pub name: &'static str,
    /// `YYYYMMDDHHMM` prefix of the name.
    pub version: i64,
    pub sql: &'static str,
}

macro_rules! migration {
    ($version:literal, $name:literal) => {
        MigrationFile {
            name: $name,
            version: $version,
            sql: include_str!(concat!("../migrations/", $name, ".sql")),
        }
    };
}

/// All migrations, oldest first. Append only; never edit an applied file.
pub const MIGRATIONS: &[MigrationFile] = &[
    migration!(202611131200, "202611131200_LIB-001_schema_v1"),
    migration!(202611141200, "202611141200_SYNC-001_sync_outbox"),
    migration!(202611141400, "202611141400_LIB-011_progress_hidden"),
    migration!(202611141600, "202611141600_MUS-001_music_library"),
    migration!(202611141730, "202611141730_TWI-007_twitch"),
    migration!(202611141800, "202611141800_LIB-008_search_index"),
    migration!(202611142000, "202611142000_CORE-011_jobs_runtime"),
    migration!(202611142200, "202611142200_META-013_artwork_metadata"),
    migration!(202611142300, "202611142300_NET-011_source_manager"),
    migration!(202611150100, "202611150100_LIB-007_folder_structure"),
    migration!(202611151400, "202611151400_LIB-009_library_queries"),
    migration!(202611151900, "202611151900_LIB-010_versions_lists"),
    migration!(202611161000, "202611161000_MUS-004_music_plays"),
    migration!(202611161100, "202611161100_UI-009_credits_ratings"),
    migration!(202611170900, "202611170900_LIB-012_profiles"),
    migration!(202611171200, "202611171200_PLAY-011_skip_segments"),
    migration!(202611171500, "202611171500_PLAY-015_skip_import_provider"),
    migration!(202611180900, "202611180900_LIB-012_pin_attempts"),
    migration!(202611191200, "202611191200_CORE-012_storage"),
    migration!(202611201000, "202611201000_NET-019_offline_copies"),
    migration!(202611211000, "202611211000_META-021_music_metadata"),
    migration!(202611221130, "202611221130_LIB-004_fingerprints"),
    migration!(202611231000, "202611231000_SYNC-010_source_sync"),
    migration!(202611241000, "202611241000_SYNC-004_key_links"),
    migration!(202611241001, "202611241001_LIB-015_v0_import_pending"),
    migration!(202611300000, "202611300000_LIB-022_categories_tags_ratings"),
    migration!(202612030000, "202612030000_LIB-023_fast_recognition"),
    migration!(202612080000, "202612080000_UI-025_personal_media"),
    migration!(202612090000, "202612090000_META-016_review_inbox"),
    migration!(202612100000, "202612100000_UI-033_personal_progress"),
    migration!(202612110000, "202612110000_SYNC-009_profile_sync"),
    migration!(202612120000, "202612120000_LIB-025_content_kinds"),
    migration!(202612140000, "202612140000_META-031_frame_search"),
    migration!(202612180000, "202612180000_MUS-018_audiobook_chapters"),
    migration!(202612200000, "202612200000_META-017_folder_rule_templates"),
    migration!(202612210000, "202612210000_SYNC-013_label_sync"),
    migration!(202612240000, "202612240000_MUS-019_audiobook_metadata"),
    migration!(202701050000, "202701050000_SYNC-007_folder_sync"),
    migration!(202701060000, "202701060000_MUS-012_server_playlists"),
    migration!(202701080000, "202701080000_META-012_clearart_contract"),
    migration!(202701130000, "202701130000_SYNC-015_auto_sync_folder"),
    migration!(202701200000, "202701200000_LIB-028_live_uploads"),
    migration!(202701210000, "202701210000_UI-057_work_airing"),
    migration!(202701220000, "202701220000_SYNC-018_sync_clock"),
    migration!(202701250000, "202701250000_META-011_anidb_files"),
    migration!(202701261700, "202701261700_MUS-017_music_sound"),
    migration!(202701271000, "202701271000_UI-066_season_artwork"),
    migration!(202701280000, "202701280000_LIB-032_watch_journal"),
    migration!(202701280900, "202701280900_SYNC-021_ui_setting_sync"),
    migration!(202701291000, "202701291000_SUB-012_cloud_sync"),
    migration!(202701301000, "202701301000_SYNC-022_cloud_state"),
    migration!(202701310900, "202701310900_UI-074_trailer_choice"),
    migration!(202702010900, "202702010900_BUG-152_extra_durations"),
    migration!(202702020900, "202702020900_SUB-020_achievements"),
    migration!(202702051000, "202702051000_BUG-232_progress_parts"),
    migration!(202702052000, "202702052000_UI-036_trailer_refused"),
    migration!(202702061000, "202702061000_META-022_hash_dataset"),
    migration!(202702071000, "202702071000_META-043_field_sources"),
    migration!(202702081000, "202702081000_META-044_work_franchise"),
    migration!(202702101000, "202702101000_TWI-053_twitch_chat"),
    migration!(202702111000, "202702111000_SUB-043_devices_of_one_person"),
    migration!(202702121000, "202702121000_BUG-480_hevc_color"),
    migration!(202702131000, "202702131000_SYNC-029_playlist_sync"),
];

impl MigrationFile {
    /// Checksum stored in the history table: FNV-1a 64 of the SQL text, as
    /// 16 hex digits. Stable across Rust versions and platforms.
    pub fn checksum(&self) -> String {
        let mut h: u64 = 0xcbf2_9ce4_8422_2325;
        for b in self.sql.bytes() {
            h ^= u64::from(b);
            h = h.wrapping_mul(0x0000_0100_0000_01b3);
        }
        format!("{h:016x}")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn versions_match_names_and_increase() {
        let mut prev = 0;
        for m in MIGRATIONS {
            assert!(m.name.starts_with(&format!("{}_", m.version)), "{}", m.name);
            assert_eq!(m.version.to_string().len(), 12, "{}", m.name);
            assert!(m.version > prev, "{} is out of order", m.name);
            prev = m.version;
        }
    }

    #[test]
    fn checksum_is_stable_and_content_based() {
        let file = |version, sql| MigrationFile {
            name: "m",
            version,
            sql,
        };
        assert_eq!(
            file(1, "SELECT 1;").checksum(),
            file(2, "SELECT 1;").checksum()
        );
        assert_ne!(
            file(1, "SELECT 1;").checksum(),
            file(1, "SELECT 2;").checksum()
        );
        // FNV-1a 64 test vector: empty input is the offset basis.
        assert_eq!(file(3, "").checksum(), "cbf29ce484222325");
    }
}
