// SPDX-License-Identifier: MPL-2.0
// EXT-005: posters for the watch. Dart says where a picture is (its cache, the
// core's loopback address or an asset of the demo library); only a small JPEG
// leaves the iPhone.
import Flutter
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Not for the main thread.
enum WatchArt {
  private static let qualities = [0.5, 0.4, 0.3]
  /// A narrower picture says nothing.
  private static let leastWidth = 60
  /// Nothing of it stays on the disk.
  private static let session = URLSession(configuration: .ephemeral)

  /// The answer to `art`: what fits into `max` bytes and is ready by
  /// `deadline`. A picture left out of all three lists is asked for again.
  static func page(
    files: [String: String], none: [String], stale: [String], for asked: [WatchArtAsk],
    shape: WatchShape, max: Int, deadline: Date
  ) -> WatchArtPage {
    var page = WatchArtPage(art: [:], none: none, stale: stale)
    for ask in asked where page.art[ask.key] == nil {
      guard let source = files[ask.key] else { continue }
      // The key itself and the marks of the list take some bytes too.
      let room = max - size(of: page) - 64
      // The first one may be made smaller; for the next ones there is another
      // request.
      if !page.art.isEmpty, room < shape.limit { break }
      let data = jpeg(from: source, shape: shape, limit: min(shape.limit, room), deadline: deadline)
      // Out of time: not a word about this picture.
      if Date() >= deadline { break }
      guard let data else {
        page.none.append(ask.key)
        continue
      }
      page.art[ask.key] = data
      if size(of: page) > max {
        page.art[ask.key] = nil
        break
      }
    }
    return page
  }

  /// The whole answer as it goes to the watch.
  static func size(of page: WatchArtPage) -> Int {
    let message = WatchReply(ok: true, page: .art(page)).message
    let data = try? PropertyListSerialization.data(fromPropertyList: message, format: .binary, options: 0)
    return data?.count ?? .max
  }

  /// JPEG quality steps 0.5, 0.4, 0.3; then the width shrinks. Nil: no such picture.
  static func jpeg(from source: String, shape: WatchShape, limit: Int, deadline: Date) -> Data? {
    guard let image = open(source, deadline: deadline) else { return nil }
    let size = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any]
    let width = size?[kCGImagePropertyPixelWidth] as? Double ?? 0
    let height = size?[kCGImagePropertyPixelHeight] as? Double ?? 0
    guard width > 0, height > 0 else { return nil }
    // The longer side is what ImageIO takes. No picture here is a scroll.
    let tall = min(2, max(1, height / width))
    var wanted = min(shape.width, Int(width))
    while Date() < deadline {
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: Int(Double(wanted) * tall),
      ]
      guard let small = CGImageSourceCreateThumbnailAtIndex(image, 0, options as CFDictionary) else {
        return nil
      }
      for quality in qualities {
        guard let data = encode(small, quality) else { return nil }
        if data.count <= limit { return data }
      }
      wanted = wanted * 3 / 4
      if wanted < leastWidth { return nil }
    }
    return nil
  }

  private static func encode(_ image: CGImage, _ quality: Double) -> Data? {
    let data = NSMutableData()
    guard
      let to = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
    CGImageDestinationAddImage(to, image, options)
    return CGImageDestinationFinalize(to) ? data as Data : nil
  }

  private static func open(_ source: String, deadline: Date) -> CGImageSource? {
    if source.hasPrefix("/") { return file(source) }
    if source.hasPrefix("asset:") {
      let key = FlutterDartProject.lookupKey(forAsset: String(source.dropFirst("asset:".count)))
      return Bundle.main.path(forResource: key, ofType: nil).flatMap(file)
    }
    // The core on this iPhone and nobody else.
    guard let url = URL(string: source), url.scheme == "http",
      url.host == "127.0.0.1" || url.host == "localhost"
    else { return nil }
    return load(url, deadline: deadline).flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
  }

  private static func file(_ path: String) -> CGImageSource? {
    CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil)
  }

  private static func load(_ url: URL, deadline: Date) -> Data? {
    let left = deadline.timeIntervalSinceNow
    guard left > 0 else { return nil }
    let box = Box()
    let done = DispatchSemaphore(value: 0)
    let task = session.dataTask(
      with: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: left)
    ) { data, response, _ in
      if (response as? HTTPURLResponse)?.statusCode == 200 { box.data = data }
      done.signal()
    }
    task.resume()
    guard done.wait(timeout: .now() + left) == .success else {
      task.cancel()
      return nil
    }
    return box.data
  }

  /// Written before the signal, read after the wait.
  private final class Box: @unchecked Sendable {
    var data: Data?
  }
}
