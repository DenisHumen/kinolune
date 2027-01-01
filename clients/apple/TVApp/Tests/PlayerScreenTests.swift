// SPDX-License-Identifier: MPL-2.0
// BUG-264: what the model of the player cannot show — the picture of the
// engine that plays now, interface sounds under a video, the audio session
// and subtitle files on the real engines.
import AlphaPlayerKit
import AVFoundation
import PACore
import SwiftUI
import XCTest
@testable import TVApp

@MainActor
final class PlayerScreenTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    private func show(_ view: some View) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.isHidden = false
        self.window = window
    }

    private func eventually(_ seconds: Double = 10, for condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    /// The system player cannot show the file after its view is on screen:
    /// the picture of the next engine takes its place.
    func testTheScreenShowsTheViewOfTheEngineThatTookOver() async throws {
        let first = FakePlayerBackend(), second = FakePlayerBackend()
        let firstView = UIView(), secondView = UIView()
        first.videoView = firstView
        first.silent = true
        first.fallback = { second }
        second.videoView = secondView
        let model = PlayerModel(itemID: "m1", library: FakePlaybackLibrary(), makeBackend: { _ in first })
        try show(PlayerView(model: model))
        let started = await eventually { firstView.window != nil }
        XCTAssertTrue(started)

        first.emit(.error(error: .Unsupported(details: "no picture in this file")))
        let taken = await eventually { secondView.window != nil && firstView.window == nil }
        XCTAssertTrue(taken, "sound without a picture")
        XCTAssertTrue(model.backend === second)
    }

    func testAFilmHoldsTheInterfaceSounds() async throws {
        let before = UISounds.shared.holds
        let backend = FakePlayerBackend()
        let model = PlayerModel(itemID: "m1", library: FakePlaybackLibrary(), makeBackend: { _ in backend })
        try show(PlayerView(model: model))
        let held = await eventually { UISounds.shared.holds == before + 1 }
        XCTAssertTrue(held)
        window?.rootViewController = UIViewController()
        let released = await eventually { UISounds.shared.holds == before }
        XCTAssertTrue(released, "the sounds are back after the player")
    }

    /// BUG-734: libmpv draws by itself, tvOS must be told that a film runs.
    func testAFilmKeepsTheScreenSaverAway() async throws {
        let backend = FakePlayerBackend()
        let model = PlayerModel(itemID: "m1", library: FakePlaybackLibrary(), makeBackend: { _ in backend })
        try show(PlayerView(model: model))
        let awake = await eventually { UIApplication.shared.isIdleTimerDisabled }
        XCTAssertTrue(awake)
        try backend.pause()
        let paused = await eventually { !UIApplication.shared.isIdleTimerDisabled }
        XCTAssertTrue(paused)
        try backend.play()
        let again = await eventually { UIApplication.shared.isIdleTimerDisabled }
        XCTAssertTrue(again)
        window?.rootViewController = UIViewController()
        let released = await eventually { !UIApplication.shared.isIdleTimerDisabled }
        XCTAssertTrue(released, "the screen saver is back after the player")
    }

    func testABroadcastHoldsTheInterfaceSounds() async throws {
        let before = UISounds.shared.holds
        let twitch = FixtureTwitch(arguments: [])
        let channel = try XCTUnwrap(twitch.channel(name: "sample_streamer"))
        try show(TwitchPlayerView(target: .live(channel), twitch: twitch))
        let held = await eventually { UISounds.shared.holds == before + 1 }
        XCTAssertTrue(held)
        window?.rootViewController = UIViewController()
        let released = await eventually { UISounds.shared.holds == before }
        XCTAssertTrue(released, "the sounds are back after the player")
    }

    /// The interface sounds leave a session that mixes with other apps.
    func testAFilmInAPlayerOfTheSystemStopsOtherApps() throws {
        let session = AVAudioSession.sharedInstance()
        let request = OpenRequest(
            items: [MediaSource(uri: "file:///no-such-film.mp4", title: nil)],
            index: 0, startPositionMs: 0, play: true
        )
        let backends: [PlayerBackend] = [
            SystemPlayerBackend(engines: [.avFoundation, .mpv]), SampleBufferBackend(engines: [.videoToolbox, .mpv]),
        ]
        for backend in backends {
            try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            try backend.open(request)
            XCTAssertEqual(session.category, .playback, "\(type(of: backend))")
            XCTAssertFalse(session.categoryOptions.contains(.mixWithOthers), "\(type(of: backend))")
            backend.close()
        }
    }

    /// The model hands the subtitle files over right after `open`, while
    /// libmpv still loads the film; also for the next file of one engine.
    func testLibmpvTakesSubtitleFilesGivenWithTheFilm() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let film = folder.appendingPathComponent("film.y4m")
        try Self.greyClip(seconds: 4).write(to: film)
        let backend = try MPVBackend()
        defer { backend.close() }
        for name in ["one.srt", "two.srt"] {
            let file = folder.appendingPathComponent(name)
            try Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8).write(to: file)
            try backend.open(OpenRequest(
                items: [MediaSource(uri: film.absoluteString, title: nil)],
                index: 0, startPositionMs: 0, play: false
            ))
            try backend.addSidecarSubtitle(uri: file.absoluteString, title: name, language: "eng")
            let added = await eventually(30) { backend.hub.state.subtitleTracks.map(\.title) == [name] }
            XCTAssertTrue(added, "\(name): \(backend.hub.state)")
            XCTAssertEqual(backend.hub.state.subtitleTracks.first?.external, true)
        }
    }

    /// An uncompressed 64×64 clip at 25 frames a second.
    private static func greyClip(seconds: Int) -> Data {
        var clip = Data("YUV4MPEG2 W64 H64 F25:1 Ip A1:1 C420jpeg\n".utf8)
        let frame = Data("FRAME\n".utf8) + Data(repeating: 128, count: 64 * 64 * 3 / 2)
        for _ in 0 ..< seconds * 25 { clip.append(frame) }
        return clip
    }
}
