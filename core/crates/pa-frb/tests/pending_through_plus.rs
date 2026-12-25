// SPDX-License-Identifier: MPL-2.0
//! SUB-014: a Kinolune+ subscriber without a TMDB key. The app starts a
//! metadata run by itself only for works that count as waiting, so films
//! must count while our service may be asked for them. A test binary of its
//! own: the switch and the subscription are global to the process.

use pa_catalog::{CancelToken, Catalog};
use pa_frb::api::entitlements::{entitlements_grant, entitlements_reset};
use pa_frb::api::library::CoreLibrary;
use pa_frb::api::provider_proxy::provider_proxy_set;

#[test]
fn films_wait_for_metadata_while_kinolune_plus_can_be_asked() {
    if pa_catalog::pa_metadata::key_source::Provider::Tmdb.has_build_key() {
        return; // A build with its own key asks TMDB in any case.
    }
    let dir = tempfile::tempdir().unwrap();
    let media = dir.path().join("media");
    std::fs::create_dir_all(&media).unwrap();
    std::fs::write(media.join("Dune (2021).mkv"), vec![7u8; 150_000]).unwrap();
    let db = dir.path().join("library.db");
    {
        let cat = Catalog::open(&db).unwrap();
        cat.add_source(None, "local", "Films", media.to_str().unwrap(), None)
            .unwrap();
        cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    }
    let lib = CoreLibrary::open(db.to_string_lossy().into()).unwrap();
    let waiting = || {
        let p = lib.pending_work("ru-RU".into(), None).unwrap();
        p.works_waiting
    };
    assert_eq!(waiting(), 0, "nobody to ask");
    provider_proxy_set(true);
    assert_eq!(waiting(), 0, "the switch alone is not a subscription");
    entitlements_grant(vec!["provider_quota".into()], None);
    assert_eq!(waiting(), 1);
    provider_proxy_set(false);
    assert_eq!(waiting(), 0, "turned off");
    provider_proxy_set(true);
    entitlements_reset();
    assert_eq!(waiting(), 0, "the subscription ended");
}
