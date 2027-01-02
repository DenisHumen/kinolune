// SPDX-License-Identifier: MPL-2.0
// DSN-055: the light of a page — what it is made of, how bright it may be,
// and that the room is dark enough wherever words stand.
@testable import TVApp
import UIKit
import os
import XCTest

final class LightTests: XCTestCase {
    private func item(_ id: String, _ kind: TVItem.Kind, poster: String? = nil, backdrop: String? = nil, show: String? = nil) -> TVItem {
        var item = TVItem(id: id, kind: kind, title: id)
        item.posterURL = poster.flatMap(URL.init)
        item.backdropURL = backdrop.flatMap(URL.init)
        item.showID = show
        return item
    }

    /// A picture of two halves: `top` over `bottom`.
    private func picture(_ width: Int, _ height: Int, top: CGFloat, bottom: CGFloat) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: width, height: height)
        return UIGraphicsImageRenderer(size: size, format: format).pngData { drawing in
            UIColor(white: top, alpha: 1).setFill()
            drawing.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height / 2))
            UIColor(white: bottom, alpha: 1).setFill()
            drawing.fill(CGRect(x: 0, y: size.height / 2, width: size.width, height: size.height / 2))
        }
    }

    /// Brightness (0…1) at a place of the image given in shares of its size.
    private func level(_ image: UIImage, _ x: CGFloat, _ y: CGFloat) throws -> Double {
        let cg = try XCTUnwrap(image.cgImage)
        let pixel = try XCTUnwrap(cg.cropping(to: CGRect(
            x: CGFloat(cg.width) * x, y: CGFloat(cg.height) * y, width: 1, height: 1
        )))
        var px = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(
            data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Double(px[0]) / 255
    }

    private func store(_ data: Data) -> LightStore { LightStore { _ in data } }

    // MARK: Sources

    func testAnEpisodeIsLitByItsShow() throws {
        let show = item("s", .show, poster: "https://a.invalid/p", backdrop: "https://a.invalid/b")
        let episode = item("e", .episode, backdrop: "https://a.invalid/still", show: "s")
        let art = try XCTUnwrap(LightArt(episode, show: show))
        XCTAssertEqual(art, LightArt(show), "the same picture for every episode")
        // Without the show its own still gives only the colours.
        let alone = try XCTUnwrap(LightArt(episode))
        XCTAssertEqual(alone.soft.absoluteString, "https://a.invalid/still")
        XCTAssertNil(alone.sharp)
        XCTAssertNil(LightArt(item("m", .movie)))
        let poster = try XCTUnwrap(LightArt(item("m", .movie, poster: "https://a.invalid/p")))
        XCTAssertNil(poster.sharp)
    }

    // MARK: Brightness

    func testABrightPictureIsCovered() {
        XCTAssertEqual(LightStore.cover(brightness: 0.2), 0)
        XCTAssertEqual(LightStore.cover(brightness: 0.5), 0.3, accuracy: 0.0001)
        XCTAssertEqual(LightStore.cover(brightness: 1), 0.4, accuracy: 0.0001)
    }

    func testTheLightKeepsItsTopAndItsBrightness() throws {
        let soft = try XCTUnwrap(store(Data()).makeSoft(picture(640, 360, top: 0.5, bottom: 0.1)))
        XCTAssertEqual(soft.size, LightStore.softSize)
        XCTAssertGreaterThan(try level(soft, 0.5, 0.05), try level(soft, 0.5, 0.95) + 0.1, "the top is up")
        let white = try XCTUnwrap(store(Data()).makeSoft(picture(640, 360, top: 1, bottom: 1)))
        XCTAssertEqual(try level(white, 0.5, 0.5), 0.6, accuracy: 0.02)
    }

    func testThePictureIsLiftedAndCovered() throws {
        let store = store(Data())
        let sharp = try XCTUnwrap(store.makeSharp(picture(1280, 720, top: 1, bottom: 1)))
        XCTAssertEqual(sharp.size, CGSize(width: 1280, height: 720))
        XCTAssertEqual(try level(sharp, 0.5, 0.5), 0.6, accuracy: 0.02)
        XCTAssertLessThan(try level(sharp, 0.5, 0.95), 0.1, "under the lifted picture is the room")
        let grey = try XCTUnwrap(store.makeSharp(picture(1280, 720, top: 0.5, bottom: 0.5)))
        XCTAssertEqual(try level(grey, 0.5, 0.5), 0.35, accuracy: 0.02)
        XCTAssertNil(store.makeSharp(picture(780, 439, top: 1, bottom: 1)), "too small for the screen")
        XCTAssertNil(store.makeSoft(Data("no picture".utf8)))
    }

    func testReadyLightIsThereAtOnce() async throws {
        let store = store(picture(1280, 720, top: 0.3, bottom: 0.3))
        let art = try XCTUnwrap(LightArt(item("m", .movie, backdrop: "https://a.invalid/b")))
        XCTAssertNil(store.readySoft(art))
        await store.warm([art])
        XCTAssertNotNil(store.readySoft(art))
        XCTAssertNil(store.readySharp(art), "only the light is made ahead")
        let sharp = await store.sharp(art)
        XCTAssertNotNil(sharp)
        XCTAssertNotNil(store.readySharp(art))
    }

    // MARK: Changing (DSN-077)

    func testTheStepsAroundTheFocusArePreparedAhead() throws {
        func film(_ id: String) -> LightArt? { LightArt(item(id, .movie, backdrop: "https://a.invalid/\(id)")) }
        let arts = [film("a"), film("b"), film("b"), nil, film("e"), LightArt(item("p", .movie, poster: "https://a.invalid/p"))]
        XCTAssertEqual(LightArt.around(0, of: arts), [film("b")].compactMap(\.self), "one picture once")
        XCTAssertEqual(LightArt.around(2, of: arts), [film("e")].compactMap(\.self), "not its own")
        XCTAssertEqual(LightArt.around(4, of: arts), [], "a poster is no picture for the screen")
        XCTAssertEqual(LightArt.around(9, of: arts), [])
    }

    func testAPictureIsMadeOnceForAllWhoWantIt() async throws {
        let data = picture(1280, 720, top: 0.3, bottom: 0.3)
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let store = LightStore { _ in
            reads.withLock { $0 += 1 }
            try? await Task.sleep(for: .milliseconds(50))
            return data
        }
        let art = try XCTUnwrap(LightArt(item("m", .movie, backdrop: "https://a.invalid/b")))
        async let one = store.sharp(art)
        async let two = store.sharp(art, within: .seconds(10))
        let (first, second) = await (one, two)
        XCTAssertNotNil(first)
        XCTAssertTrue(first === second)
        XCTAssertEqual(reads.withLock { $0 }, 1)
    }

    func testAStepDoesNotWaitLongForAPicture() async throws {
        let store = LightStore { _ in
            try? await Task.sleep(for: .seconds(3))
            return nil
        }
        let art = try XCTUnwrap(LightArt(item("m", .movie, backdrop: "https://a.invalid/b")))
        let start = ContinuousClock.now
        let late = await store.sharp(art, within: .milliseconds(100))
        XCTAssertNil(late)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
    }

    /// Without the network a picture is asked for again, a small one is not.
    func testOnlyASmallPictureIsGivenUp() async throws {
        let art = try XCTUnwrap(LightArt(item("m", .movie, backdrop: "https://a.invalid/b")))
        let away = LightStore { _ in nil }
        _ = await away.sharp(art)
        XCTAssertFalse(away.hasNoSharp(art))
        let small = store(picture(780, 439, top: 1, bottom: 1))
        _ = await small.sharp(art)
        XCTAssertTrue(small.hasNoSharp(art))
    }

    func testAWalkIsTwoStepsCloseTogether() {
        let now = Date()
        XCTAssertTrue(LampPace.isWalk(since: now.addingTimeInterval(-0.2), now: now))
        XCTAssertFalse(LampPace.isWalk(since: now.addingTimeInterval(-0.5), now: now))
        XCTAssertEqual(LampPace.side(from: 1, to: 2), 1)
        XCTAssertEqual(LampPace.side(from: 3, to: 2), -1)
        XCTAssertEqual(LampPace.side(from: nil, to: 2), 0)
        // The edges of a moved picture stay outside the screen.
        XCTAssertLessThanOrEqual(LampPace.shift, 1920 * (LampPace.scale - 1) / 2)
        XCTAssertLessThanOrEqual(LampPace.driftShift / 2, 1920 * (LampPace.driftScale - 1) / 2)
    }

    // MARK: Shade

    /// Contrast of the palette's text on pure white under `shade` of the room.
    private func contrast(under shade: Double) -> Double {
        func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let behind = lin(shade * 8 / 255 + (1 - shade)), text = lin(244 / 255)
        return (max(text, behind) + 0.05) / (min(text, behind) + 0.05)
    }

    func testTheTabsReadOverWhite() {
        for page in [LampShade.Page.home, .film, .show] {
            for y in stride(from: 46.0, through: 114, by: 4) {
                XCTAssertGreaterThanOrEqual(contrast(under: LampShade.over(page, x: 1500, y: y)), 4.5, "\(page) \(y)")
            }
        }
    }

    /// Both ends of the widest text, also 40 points higher than planned: the
    /// page follows the system's inset, the picture does not.
    func testWordsStandInTheDark() {
        for lift in [0.0, 40] {
            for y in [532.0, 636, 708, 828, 960] {
                for x in [80.0, 980] {
                    XCTAssertGreaterThanOrEqual(LampShade.over(.film, x: x, y: y - lift), 0.78, "film \(x) \(y - lift)")
                }
            }
            for y in [170.0, 278, 334, 414, 534, 640, 941] {
                for x in [80.0, 1060] {
                    XCTAssertGreaterThanOrEqual(LampShade.over(.show, x: x, y: y - lift), 0.78, "show \(x) \(y - lift)")
                }
            }
        }
        XCTAssertGreaterThanOrEqual(LampShade.over(.home, x: 80, y: 844), 0.99)
    }

    func testTheMiddleOfThePictureIsClear() {
        XCTAssertLessThan(LampShade.over(.home, x: 960, y: 360), 0.05)
        XCTAssertLessThan(LampShade.over(.film, x: 1600, y: 360), 0.05)
    }
}
