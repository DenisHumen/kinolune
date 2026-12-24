// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-001: QA-002 MKV samples play, and the linked libmpv is LGPL.

import AlphaPlayerKit
import Foundation
import PACore
import XCTest

final class MPVMediaTests: XCTestCase {
    func testLinkedMPVIsLGPL() {
        let report = MPVBuildInfo.report()
        print("mpv: \(report.mpvVersion ?? "?"), FFmpeg: \(report.ffmpegVersion ?? "?"), API \(MPVBuildInfo.clientAPIVersion)")
        print("mpv-configuration: \(report.mpvConfiguration ?? "?")")
        XCTAssertNotNil(report.mpvVersion, "mpv starts")
        #if canImport(Darwin)
        // Apple builds link our LGPL-2.1 libmpv (MPVLGPL), no opt-out.
        // (Only the Linux dev run, which uses the distro libmpv, is exempt.)
        XCTAssertTrue(report.isLGPL, "libmpv must be built with -Dgpl=false")
        #endif
    }

    /// Every MKV of QA-002 that was generated opens and plays.
    func testQAMediaMKVsPlay() throws {
        let dir = try TestMedia.directory("PA_QA_MEDIA")
        let files = (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "mkv" }
            .sorted { $0.path < $1.path }
        XCTAssertFalse(files.isEmpty, "no MKV files in \(dir.path)")
        for file in files {
            let name = file.path.replacingOccurrences(of: dir.path + "/", with: "")
            // The app's decoder setting (VideoToolbox, software fallback), so
            // the samples play as they would in the app.
            var configuration = MPVEngineConfiguration.headless
            configuration.hardwareDecoding = true
            let engine = try MPVEngine(configuration: configuration)
            defer { try? engine.closeEngine() }
            try engine.openMedia(request: OpenRequest(
                items: [MediaSource(uri: file.absoluteString, title: nil)], index: 0, startPositionMs: 0, play: true
            ))
            // Event-driven, with generous deadlines: a load normally takes a
            // fraction of a second, but on a busy CI simulator VM one took
            // more than 20 s (PR #484).
            waitUntil(timeout: 60, poll: 0.1) {
                engine.settle(timeout: 1)
                let state = engine.state()
                return state.loaded || state.error != nil
            }
            var state = engine.state()
            XCTAssertNil(state.error, "\(name): \(String(describing: state.error))")
            XCTAssertTrue(state.loaded, "\(name) loads")
            XCTAssertGreaterThan(state.durationMs, 0, name)
            XCTAssertFalse(state.audioTracks.isEmpty && state.videoWidth == nil, "\(name) has tracks")
            // 1 s of media (or half of a short file), measured on the clock
            // of mpv rather than in wall time: a software-decoded 1080p HEVC
            // Main10 sample or a starved simulator can run below real time.
            // With audio, the audio clock (`audio-pts`, null audio output in
            // real time) must advance as well, not only the video.
            let expected = min(UInt64(1_000), state.durationMs / 2)
            let hasAudio = !state.audioTracks.isEmpty
            var audioClock: Double?
            let started = Date()
            waitUntil(timeout: 30, poll: 0.1) {
                engine.settle(timeout: 1)
                state = engine.state()
                audioClock = engine.audioClockMs ?? audioClock
                if state.completed || state.error != nil { return true }
                return state.positionMs >= expected && (!hasAudio || (audioClock ?? 0) >= Double(expected))
            }
            let wall = Date().timeIntervalSince(started)
            XCTAssertNil(state.error, "\(name) plays without error: \(String(describing: state.error))")
            XCTAssertTrue(state.positionMs >= expected || state.completed,
                          "\(name) plays: \(state.positionMs) ms after \(String(format: "%.1f", wall)) s")
            if hasAudio {
                XCTAssertTrue((audioClock ?? 0) >= Double(expected) || state.completed,
                              "\(name): audio clock at \(audioClock.map { "\(Int($0)) ms" } ?? "none") after "
                                  + "\(String(format: "%.1f", wall)) s")
            }
            let stats = try engine.stats()
            print("QA-002 \(name): reached \(state.positionMs) ms (audio clock \(audioClock.map { "\(Int($0))" } ?? "-") ms) "
                + "in \(String(format: "%.1f", wall)) s wall time, "
                + "hwdec \(stats.hwDecoding == true ? "yes" : "no")")
            print("QA-002 \(name): \(state.durationMs) ms, \(state.videoWidth ?? 0)x\(state.videoHeight ?? 0), "
                + "video \(stats.videoCodec ?? "-"), audio \(stats.audioCodec ?? "-"), "
                + "\(state.audioTracks.count) audio, \(state.subtitleTracks.count) subtitles, at \(state.positionMs) ms")
        }
    }

    private func open(_ file: URL) throws -> MPVEngine {
        let engine = try MPVEngine(configuration: .headless)
        try engine.openMedia(request: OpenRequest(
            items: [MediaSource(uri: file.absoluteString, title: nil)], index: 0, startPositionMs: 1_000, play: false
        ))
        XCTAssertTrue(waitUntil(timeout: 60) {
            engine.settle(timeout: 1)
            return engine.state().loaded
        }, file.lastPathComponent)
        return engine
    }

    /// BUG-265: libmpv gets a Windows-1251 file as a copy in UTF-8, which is
    /// deleted with the engine; a file in UTF-8 it reads itself.
    func testOldSubtitleFiles() throws {
        let film = try TestMedia.directory("PA_PLAYER_FIXTURES").appendingPathComponent("contract-1.mkv")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("old-subtitles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let srt = "1\n00:00:00,500 --> 00:00:04,000\nЁлки-палки\n"
        let cases: [(String, String.Encoding, Bool)] = [("old.ru.srt", .windowsCP1251, true), ("new.ru.srt", .utf8, false)]
        for (name, encoding, copied) in cases {
            let file = dir.appendingPathComponent(name)
            try XCTUnwrap(srt.data(using: encoding)).write(to: file)
            let engine = try open(film)
            defer { try? engine.closeEngine() }
            try engine.addExternalSubtitle(uri: file.absoluteString, title: nil)
            try engine.seek(positionMs: 1_500)
            waitUntil(timeout: 20) { engine.mpvProperty("sub-text")?.contains("Ёлки-палки") == true }
            XCTAssertEqual(engine.mpvProperty("sub-text"), "Ёлки-палки", name)
            let path = try XCTUnwrap(engine.mpvProperty("current-tracks/sub/external-filename"))
            XCTAssertEqual(URL(fileURLWithPath: path).lastPathComponent, name)
            XCTAssertEqual(path != file.path, copied, path)
            try engine.closeEngine()
            XCTAssertEqual(FileManager.default.fileExists(atPath: path), !copied, path)
        }
    }

    #if canImport(Darwin)
    /// BUG-265: only half-frames are joined. (The libmpv of a Linux
    /// distribution may be too old for `auto`.)
    func testInterlacedFilmsAreDeinterlaced() throws {
        let dir = try TestMedia.directory("PA_PLAYER_FIXTURES")
        for (name, active) in [("interlaced.mkv", "yes"), ("progressive.mkv", "no")] {
            let engine = try open(dir.appendingPathComponent(name))
            defer { try? engine.closeEngine() }
            XCTAssertEqual(engine.mpvProperty("deinterlace"), "auto")
            try engine.play()
            waitUntil(timeout: 20) { (engine.playbackClockMs ?? 0) > 1_500 && engine.mpvProperty("deinterlace-active") == active }
            XCTAssertEqual(engine.mpvProperty("deinterlace-active"), active, name)
        }
    }
    #endif
}
