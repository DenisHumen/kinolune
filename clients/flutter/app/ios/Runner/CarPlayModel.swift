// SPDX-License-Identifier: MPL-2.0
import Foundation
import ImageIO
import UIKit

/// MUS-014: what Dart answers on `app.kinolune/carplay`
/// (lib/platform/carplay.dart) and the limits of CarPlay. No CarPlay calls
/// here, so it is tested without a car (RunnerTests/CarPlayModelTests.swift).
struct CarPlayItem: Equatable {
  enum Kind: String {
    case page, track, shuffle
  }

  let id: String
  let title: String
  let kind: Kind
  var subtitle: String?
  /// The address of the cover, for `cover`.
  var art: String?
  /// The library id of the track, for the «playing» mark.
  var track: String?

  init?(_ value: Any?) {
    guard let map = value as? [String: Any], let id = map["id"] as? String,
      let title = map["title"] as? String,
      let kind = (map["kind"] as? String).flatMap(Kind.init(rawValue:))
    else { return nil }
    self.id = id
    self.title = title
    self.kind = kind
    subtitle = map["subtitle"] as? String
    art = map["art"] as? String
    track = map["track"] as? String
  }
}

struct CarPlayPage: Equatable {
  let id: String
  let title: String
  /// Shown when there are no items.
  let empty: String
  let items: [CarPlayItem]

  /// At most `limit` items: CarPlay drops the rest or refuses the list.
  init?(_ value: Any?, limit: Int) {
    guard let map = value as? [String: Any], let id = map["id"] as? String,
      let title = map["title"] as? String
    else { return nil }
    self.id = id
    self.title = title
    empty = map["empty"] as? String ?? ""
    let all = (map["items"] as? [Any] ?? []).compactMap(CarPlayItem.init)
    items = Array(all.prefix(max(limit, 0)))
  }
}

/// The answer to `root`.
enum CarPlayRoot: Equatable {
  /// Dart is not ready.
  case loading
  /// The library is not shown; why.
  case message(String)
  case tabs([CarPlayPage])

  init(_ value: Any?, tabs: Int, items: Int) {
    guard let map = value as? [String: Any] else {
      self = .loading
      return
    }
    if let list = map["tabs"] as? [Any] {
      // One tab more than allowed is an exception.
      let pages = list.compactMap { CarPlayPage($0, limit: items) }.prefix(max(tabs, 0))
      self = pages.isEmpty ? .loading : .tabs(Array(pages))
    } else if let text = map["message"] as? String {
      self = .message(text)
    } else {
      self = .loading
    }
  }
}

/// The state of the player: `playing`.
struct CarPlayPlaying: Equatable {
  var track: String?
  var playing = false
  var shuffle = false
  /// `off`, `all` or `one`.
  var repeatMode = "off"

  init() {}

  init(_ value: Any?) {
    guard let map = value as? [String: Any] else { return }
    track = map["track"] as? String
    playing = map["playing"] as? Bool ?? false
    shuffle = map["shuffle"] as? Bool ?? false
    repeatMode = map["repeat"] as? String ?? "off"
  }

  /// The mark is on the track that sounds, not on a paused one.
  func marks(_ track: String?) -> Bool { playing && track != nil && track == self.track }
}

enum CarPlayStack {
  /// Screens an audio app may have on each other, the root and Now Playing
  /// among them.
  static let maximumDepth = 5

  static func canPush(on depth: Int) -> Bool { depth < maximumDepth }
}

enum CarPlayCover {
  /// The answer to `cover`, a file or the bytes of a picture, cut to a square
  /// of `side` pixels. On the processor: the app has no window here, so it may
  /// not use the GPU. Any thread.
  static func image(path: String?, data: Data?, side: Int, scale: CGFloat) -> UIImage? {
    let source: CGImageSource?
    if let path {
      source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil)
    } else if let data {
      source = CGImageSourceCreateWithData(data as CFData, nil)
    } else {
      source = nil
    }
    guard let source, side > 0, let long = longSide(source, side: side) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: long,
    ]
    guard let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { return nil }
    let edge = min(small.width, small.height)
    let square = CGRect(
      x: (small.width - edge) / 2, y: (small.height - edge) / 2, width: edge, height: edge)
    return small.cropping(to: square).map { UIImage(cgImage: $0, scale: scale, orientation: .up) }
  }

  /// The long side that leaves the short one `side` pixels.
  private static func longSide(_ source: CGImageSource, side: Int) -> Int? {
    guard
      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = info[kCGImagePropertyPixelWidth] as? Int,
      let height = info[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
    else { return nil }
    let long = Double(max(width, height)) / Double(min(width, height)) * Double(side)
    // A strip is not a cover; it does not get to be decoded large.
    return Int(min(long.rounded(.up), Double(side * 4)))
  }
}
