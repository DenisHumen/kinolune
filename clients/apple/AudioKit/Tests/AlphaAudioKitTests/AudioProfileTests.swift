// SPDX-License-Identifier: MPL-2.0
// MUS-016: the profile maps to the same mpv properties as pa_player's
// AudioProfile (audio_profile_test.dart).

import AlphaAudioKit
import XCTest

final class AudioProfileTests: XCTestCase {
    func testDefaultsMatchTheDartProfile() {
        XCTAssertEqual(AudioProfile().mpvProperties, [
            "gapless-audio": "yes",
            "prefetch-playlist": "yes",
            "replaygain": "track",
            "replaygain-preamp": "0.00",
            "replaygain-clip": "no",
            "replaygain-fallback": "0.00",
            "audio-exclusive": "no",
        ])
    }

    func testMapsEveryField() {
        let profile = AudioProfile(
            gapless: false,
            replayGain: .album,
            preampDb: 3.5,
            preventClipping: false,
            fallbackDb: -6.0206,
            exclusive: true
        )
        XCTAssertEqual(profile.mpvProperties, [
            "gapless-audio": "no",
            "prefetch-playlist": "no",
            "replaygain": "album",
            "replaygain-preamp": "3.50",
            "replaygain-clip": "yes",
            "replaygain-fallback": "-6.02",
            "audio-exclusive": "yes",
        ])
        XCTAssertEqual(AudioProfile(replayGain: .off).mpvProperties["replaygain"], "no")
    }

    func testClampsGains() {
        let profile = AudioProfile(preampDb: 40, fallbackDb: -500)
        XCTAssertEqual(profile.mpvProperties["replaygain-preamp"], "15.00")
        XCTAssertEqual(profile.mpvProperties["replaygain-fallback"], "-200.00")
        XCTAssertEqual(AudioProfile(preampDb: -99, fallbackDb: 99).mpvProperties["replaygain-preamp"], "-15.00")
        XCTAssertEqual(AudioProfile(fallbackDb: 99).mpvProperties["replaygain-fallback"], "60.00")
    }

    func testAutoResolvesToAlbumOnlyForOneAlbumInOrder() {
        let auto = AudioProfile()
        XCTAssertEqual(auto.resolved(albumKeys: ["a", "a"], shuffled: false).replayGain, .album)
        XCTAssertEqual(auto.resolved(albumKeys: ["a", "a"], shuffled: true).replayGain, .track)
        XCTAssertEqual(auto.resolved(albumKeys: ["a", "b"], shuffled: false).replayGain, .track)
        XCTAssertEqual(auto.resolved(albumKeys: ["a", nil], shuffled: false).replayGain, .track)
        XCTAssertEqual(auto.resolved(albumKeys: ["", ""], shuffled: false).replayGain, .track)
        XCTAssertEqual(auto.resolved(albumKeys: [], shuffled: false).replayGain, .track)
        // Explicit modes are kept.
        let track = AudioProfile(replayGain: .track)
        XCTAssertEqual(track.resolved(albumKeys: ["a", "a"], shuffled: false), track)
        let off = AudioProfile(replayGain: .off)
        XCTAssertEqual(off.resolved(albumKeys: ["a"], shuffled: false), off)
    }
}
