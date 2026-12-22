// SPDX-License-Identifier: MPL-2.0
import Foundation

/// The download queue as Dart reports it (lib/offline/background_downloads.dart):
/// counts by what keeps the downloads from running, and the one being shown.
struct DownloadSnapshot: Equatable {
  /// Unfinished downloads.
  var active = 0
  /// Running, or will run without the user.
  var runnable = 0
  /// Waiting for a network ("Wi-Fi only" on cellular, or offline).
  var blockedByNetwork = 0
  /// Paused by the user.
  var paused = 0
  /// Paused by the app for Low Power Mode while it is not visible.
  var held = 0
  var jobId: Int64?
  var title: String?
  var bytesDone: Int64 = 0
  var bytesTotal: Int64?

  init() {}

  init(_ map: [String: Any]) {
    func int(_ key: String) -> Int { (map[key] as? NSNumber)?.intValue ?? 0 }
    active = int("active")
    runnable = int("runnable")
    blockedByNetwork = int("blockedByNetwork")
    paused = int("paused")
    held = int("held")
    jobId = (map["jobId"] as? NSNumber)?.int64Value
    title = map["title"] as? String
    bytesDone = (map["bytesDone"] as? NSNumber)?.int64Value ?? 0
    bytesTotal = (map["bytesTotal"] as? NSNumber)?.int64Value
  }
}

/// Pure decisions of the background downloads (NET-022, ADR-0261).
enum DownloadPolicy {
  /// How long a background launch waits for the network before it gives the
  /// time back to the system.
  static let networkGrace: TimeInterval = 20

  /// The process is kept going only while something downloads.
  static func keepsProcess(_ s: DownloadSnapshot) -> Bool { s.runnable > 0 }

  /// A later background launch is asked for while a download would go on by
  /// itself: it runs, waits for a network or for the end of Low Power Mode.
  static func needsKick(_ s: DownloadSnapshot) -> Bool {
    s.runnable > 0 || s.blockedByNetwork > 0 || s.held > 0
  }

  /// "1,2 GB / 4 GB", with "+2" for the other downloads. No words, so there
  /// is nothing to translate; the numbers follow the system language.
  static func subtitle(_ s: DownloadSnapshot, locale: Locale = .current) -> String {
    let style = ByteCountFormatStyle(style: .file, locale: locale)
    var text = s.bytesDone.formatted(style)
    if let total = s.bytesTotal, total > 0 {
      text = "\(min(s.bytesDone, total).formatted(style)) / \(total.formatted(style))"
    }
    let more = s.runnable - 1
    return more > 0 ? "\(text)  +\(more)" : text
  }
}

/// One progress over all downloads of a background run. The system ends a
/// task whose progress stands still, so it is counted finely, and a finished
/// download stays counted when the next one starts.
struct DownloadProgress: Equatable {
  /// Units of one download.
  static let unit: Int64 = 1_000_000

  private(set) var completed: Int64 = 0
  private(set) var total: Int64 = DownloadProgress.unit
  private var seen: Set<Int64> = []

  mutating func update(_ s: DownloadSnapshot) {
    guard let job = s.jobId else { return }
    seen.insert(job)
    let before = Int64(seen.count - 1)
    total = max(total, (before + Int64(max(s.active, 1))) * Self.unit)
    completed = max(completed, before * Self.unit + Self.part(s))
  }

  private static func part(_ s: DownloadSnapshot) -> Int64 {
    let done = Double(max(s.bytesDone, 0))
    if let size = s.bytesTotal, size > 0 {
      return Int64(min(done / Double(size), 1) * Double(unit))
    }
    // The size is not known: closer to the end with every byte, never there.
    return Int64(done / (done + 256 * 1024 * 1024) * Double(unit))
  }
}
