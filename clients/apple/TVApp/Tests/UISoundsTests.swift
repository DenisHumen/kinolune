// SPDX-License-Identifier: MPL-2.0
// UI-065: interface sounds of the tvOS app — what plays, the throttle of a
// held direction, one sound per gesture, the setting and silence.
@testable import TVApp
import XCTest

private final class FakeBackend: UISoundsBackend {
    var played: [String] = []
    var preloads = 0
    func preload(_ files: [String]) { preloads += 1 }
    func play(_ file: String) { played.append(file) }
}

@MainActor
final class UISoundsTests: XCTestCase {
    private var now: TimeInterval = 1000
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "UISoundsTests")
        defaults.removePersistentDomain(forName: "UISoundsTests")
    }

    /// A service whose gestures are flushed by the test, not by a timer.
    private func service(
        _ backend: FakeBackend, systemQuiet: Bool = false
    ) -> UISounds {
        UISounds(
            backend: backend,
            defaults: defaults,
            clock: { [unowned self] in now },
            systemQuiet: { systemQuiet },
            gather: 3600
        )
    }

    private func press(_ s: UISounds, _ sounds: UISound..., after: TimeInterval = 1) {
        for sound in sounds { s.fire(sound) }
        s.flush()
        now += after
    }

    func testOnByDefaultAndKept() {
        let backend = FakeBackend()
        let s = service(backend)
        XCTAssertTrue(s.enabled)
        s.enabled = false
        XCTAssertFalse(service(FakeBackend()).enabled)
    }

    func testEverySoundPlaysAndIsPreloadedOnce() {
        let backend = FakeBackend()
        let s = service(backend)
        for sound in UISound.allCases { press(s, sound) }
        XCTAssertEqual(backend.played.count, UISound.allCases.count)
        XCTAssertEqual(backend.preloads, 1)
    }

    func testAHeldDirectionTicksAtMostEvery70msInThreePitches() {
        let backend = FakeBackend()
        let s = service(backend)
        for _ in 0..<30 { press(s, .focus, after: 0.025) }
        XCTAssertLessThanOrEqual(backend.played.count, 11)
        XCTAssertGreaterThanOrEqual(backend.played.count, 5)
        XCTAssertEqual(Set(backend.played), ["focus", "focus_2", "focus_3"])
    }

    func testOneGesturePlaysTheMostTellingSound() {
        let backend = FakeBackend()
        let s = service(backend)
        press(s, .focus, .page)
        press(s, .select, .toggleOn)
        press(s, .select, .back)
        XCTAssertEqual(backend.played, ["page", "toggle_on", "select"])
    }

    func testOffOrUnderAVideoIsSilent() {
        let backend = FakeBackend()
        let s = service(backend)
        s.enabled = false
        press(s, .select)
        XCTAssertTrue(backend.played.isEmpty)
        s.enabled = true

        let release = s.holdQuiet()
        press(s, .select)
        XCTAssertTrue(backend.played.isEmpty)
        release()
        release()
        var video = true
        s.quiet = { video }
        press(s, .select)
        XCTAssertTrue(backend.played.isEmpty)
        video = false
        press(s, .select)
        XCTAssertEqual(backend.played, ["select"])

        let other = FakeBackend()
        let busy = service(other, systemQuiet: true)
        press(busy, .select)
        XCTAssertTrue(other.played.isEmpty, "another app plays: secondary audio stays quiet")
    }

    func testRouterSoundsForTabsPushAndBack() {
        var sounds: [UISound] = []
        let router = AppRouter(sound: { sounds.append($0) })
        router.selection = .movies
        router.selection = .movies
        router.open(.item(id: "m1"))
        XCTAssertTrue(router.pop())
        XCTAssertFalse(router.pop())
        XCTAssertEqual(sounds, [.page, .select, .back])
    }

    func testTheSoundFilesAreInTheApp() {
        for sound in UISound.allCases {
            for file in sound.files {
                XCTAssertNotNil(
                    Bundle.main.url(forResource: file, withExtension: "wav"),
                    "\(file).wav is not in the app bundle"
                )
            }
        }
    }
}
