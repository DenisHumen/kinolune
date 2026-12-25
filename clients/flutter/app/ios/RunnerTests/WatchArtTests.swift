// SPDX-License-Identifier: MPL-2.0
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Runner

/// EXT-005: posters for the watch.
struct WatchArtTests {
  private let folder: URL
  private var soon: Date { Date().addingTimeInterval(20) }

  init() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("art-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  /// Noise: the worst case for JPEG.
  private func picture(_ name: String, width: Int, height: Int) throws -> String {
    var state: UInt32 = 1
    let bytes = (0..<width * height * 4).map { _ -> UInt8 in
      state = state &* 1_664_525 &+ 1_013_904_223
      return UInt8(state >> 24)
    }
    let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
    let image = try #require(
      CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    let url = folder.appendingPathComponent(name)
    let to = try #require(
      CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(to, image, nil)
    #expect(CGImageDestinationFinalize(to))
    return url.path
  }

  private func width(_ data: Data) throws -> Int {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)).width
  }

  @Test func aPosterIsMadeSmall() throws {
    let path = try picture("a.png", width: 600, height: 900)
    let data = try #require(
      WatchArt.jpeg(from: path, shape: .poster, limit: 1_000_000, deadline: soon))
    #expect(try width(data) == 180)
    let noise = try picture("b.png", width: 180, height: 270)
    let tight = try #require(
      WatchArt.jpeg(from: noise, shape: .poster, limit: 4000, deadline: soon))
    #expect(tight.count <= 4000)
    #expect(try width(tight) < 180)
  }

  @Test func onlyFilesAndThisIPhoneAreRead() throws {
    let text = folder.appendingPathComponent("b.jpg")
    try Data("not a picture".utf8).write(to: text)
    for source in [
      folder.appendingPathComponent("missing.jpg").path, text.path, "asset:missing.jpg",
      "https://example.com/a.jpg", "http://example.com/a.jpg", "file:///a.jpg", "",
    ] {
      #expect(WatchArt.jpeg(from: source, shape: .poster, limit: 14000, deadline: soon) == nil)
    }
  }

  @Test func theAnswerStaysBelowItsLimit() throws {
    let keys = ["a", "b", "c", "d"]
    var files: [String: String] = [:]
    for key in keys { files[key] = try picture("\(key).png", width: 400, height: 600) }
    let asked = keys.map { WatchArtAsk(id: "m\($0)", key: $0) }
    for max in [8000, 20000, 45000] {
      let page = WatchArt.page(
        files: files, none: [], stale: [], for: asked, shape: .poster, max: max, deadline: soon)
      #expect(WatchArt.size(of: page) <= max)
      #expect(page.art["a"] != nil)
      // What did not fit is asked for again, it is not missing.
      #expect(page.none.isEmpty)
    }
  }

  @Test func missingIsNotLate() throws {
    let asked = [WatchArtAsk(id: "m1", key: "a"), WatchArtAsk(id: "m2", key: "b")]
    let files = ["a": folder.appendingPathComponent("missing.jpg").path]
    let page = WatchArt.page(
      files: files, none: [], stale: ["b"], for: asked, shape: .wide, max: 45000, deadline: soon)
    #expect(page == WatchArtPage(art: [:], none: ["a"], stale: ["b"]))
    let late = WatchArt.page(
      files: files, none: [], stale: [], for: asked, shape: .wide, max: 45000, deadline: Date())
    #expect(late == WatchArtPage(art: [:]))
  }
}
