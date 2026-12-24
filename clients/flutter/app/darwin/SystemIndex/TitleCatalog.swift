// SPDX-License-Identifier: MPL-2.0
// UI-077 (ADR-NNNN): films and shows of the library as Siri, Shortcuts and
// Spotlight see them. Siri asks for a title while Dart does not run, so the
// app keeps this small copy in its own container. No file: nothing may be
// shown (a lock, a PIN, a kid), or nothing was written yet.
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A film or a show.
struct CatalogTitle: Codable, Equatable {
  /// Library id of `kinolune://item/<id>`.
  var id: String
  var title: String
  var original: String?
  var year: Int?
  var show: Bool
  /// Names the picture the poster file was made from; nil without a file.
  var art: String?

  /// «2019 · Film».
  var details: String {
    let kind =
      show
      ? NSLocalizedString("Show", comment: "UI-077") : NSLocalizedString("Film", comment: "UI-077")
    return year.map { "\($0) · \(kind)" } ?? kind
  }
}

struct TitleCatalog: Codable, Equatable {
  /// A file of another version is written anew.
  static let currentVersion = 1

  var version = TitleCatalog.currentVersion
  /// The language of the texts in Spotlight.
  var language: String
  var titles: [String: CatalogTitle] = [:]
  /// Titles Siri knows by name, the likeliest first.
  var suggested: [String] = []

  init(language: String) { self.language = language }

  /// Titles that have every word of `text` in one of their names, the closest
  /// first. Case and accents do not matter.
  func search(_ text: String, limit: Int = 20) -> [CatalogTitle] {
    let query = Self.words(text)
    guard !query.isEmpty else { return [] }
    let whole = query.joined(separator: " ")
    let rank = Dictionary(
      suggested.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    return titles.values
      .compactMap { title -> (Int, CatalogTitle)? in
        let scores = [title.title, title.original].compactMap { $0 }
          .compactMap { Self.score(Self.words($0), query, whole) }
        return scores.min().map { ($0, title) }
      }
      .sorted { a, b in
        if a.0 != b.0 { return a.0 < b.0 }
        let (x, y) = (rank[a.1.id] ?? Int.max, rank[b.1.id] ?? Int.max)
        if x != y { return x < y }
        return (a.1.title, a.1.id) < (b.1.title, b.1.id)
      }
      .prefix(limit).map(\.1)
  }

  /// 0 the same name, 1 it begins so, 2 has the words; nil otherwise.
  private static func score(_ name: [String], _ query: [String], _ whole: String) -> Int? {
    let joined = name.joined(separator: " ")
    if joined == whole { return 0 }
    if joined.hasPrefix(whole) { return 1 }
    return query.allSatisfy { word in name.contains { $0.hasPrefix(word) } } ? 2 : nil
  }

  private static func words(_ text: String) -> [String] {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
      .components(separatedBy: CharacterSet.alphanumerics.inverted)
      .filter { !$0.isEmpty }
  }
}

/// The files of the catalog.
struct TitleStore {
  /// The longer side of a poster, in pixels.
  static let posterSide = 360

  let directory: URL

  private var file: URL { directory.appendingPathComponent("titles.json") }
  private var posters: URL { directory.appendingPathComponent("posters", isDirectory: true) }

  /// In the app's own container: the intents run in the app's process.
  static let shared = TitleStore(
    directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent(Bundle.main.bundleIdentifier ?? "app.kinolune", isDirectory: true)
      .appendingPathComponent("SystemIndex", isDirectory: true))

  /// The language the app speaks to the system.
  static var language: String { Bundle.main.preferredLocalizations.first ?? "en" }

  /// Nil: none, or of another version or language.
  func read() -> TitleCatalog? {
    guard let data = try? Data(contentsOf: file),
      let catalog = try? JSONDecoder().decode(TitleCatalog.self, from: data),
      catalog.version == TitleCatalog.currentVersion, catalog.language == Self.language
    else { return nil }
    return catalog
  }

  func write(_ catalog: TitleCatalog) throws {
    try prepare()
    try JSONEncoder().encode(catalog).write(to: file, options: .atomic)
  }

  func clear() throws {
    guard FileManager.default.fileExists(atPath: directory.path) else { return }
    try FileManager.default.removeItem(at: directory)
  }

  func poster(_ id: String) -> Data? { try? Data(contentsOf: posterFile(id)) }

  func removePoster(_ id: String) {
    try? FileManager.default.removeItem(at: posterFile(id))
  }

  /// Keeps a small JPEG of `picture`; false when it is not a picture.
  func keepPoster(_ picture: CGImageSource, for id: String) throws -> Bool {
    let small: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: Self.posterSide,
    ]
    let out = NSMutableData()
    guard let image = CGImageSourceCreateThumbnailAtIndex(picture, 0, small as CFDictionary),
      let jpeg = CGImageDestinationCreateWithData(
        out, UTType.jpeg.identifier as CFString, 1, nil)
    else { return false }
    CGImageDestinationAddImage(
      jpeg, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    guard CGImageDestinationFinalize(jpeg) else { return false }
    try prepare()
    try (out as Data).write(to: posterFile(id), options: .atomic)
    return true
  }

  /// An id may hold anything: the name of its file is a hash.
  private func posterFile(_ id: String) -> URL {
    let name = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    return posters.appendingPathComponent(name).appendingPathExtension("jpg")
  }

  private func prepare() throws {
    try FileManager.default.createDirectory(at: posters, withIntermediateDirectories: true)
    // The library makes it again: no place for it in a backup.
    var place = directory
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try place.setResourceValues(values)
  }
}

/// `kinolune://` links of the system (lib/platform/app_links.dart).
enum SystemLink {
  static let resume = "kinolune://continue"

  static func play(_ id: String) -> String { "kinolune://play/" + escape(id) }
  static func item(_ id: String) -> String { "kinolune://item/" + escape(id) }
  static func search(_ query: String) -> String { "kinolune://search?q=" + escape(query) }

  /// The page of a title found in Spotlight, or what another device hands
  /// over (UI-082); nil for other activities.
  static func of(_ activity: NSUserActivity) -> String? {
    if let link = HandoffTitle.link(of: activity) { return link }
    guard activity.activityType == TitleSpotlight.activityType,
      let id = activity.userInfo?[TitleSpotlight.activityID] as? String, !id.isEmpty
    else { return nil }
    return item(id)
  }

  /// Hands a link to Dart, now or when it asks (LaunchLinks). On the main
  /// thread.
  static func open(_ link: String) {
    guard echo.isNew(link, at: TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1e9) else { return }
    #if os(macOS)
      LaunchLinks.shared.show(link)
    #else
      LaunchLinks.shared.open([link])
    #endif
  }

  private static var echo = LinkEcho()

  private static func escape(_ text: String) -> String {
    let plain = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    return text.addingPercentEncoding(withAllowedCharacters: plain) ?? ""
  }
}

/// One tap on a result of Spotlight may come twice: as an `OpenIntent` and as
/// a user activity. The second is dropped.
struct LinkEcho {
  static let time: TimeInterval = 3

  private var last: (link: String, at: TimeInterval)?

  mutating func isNew(_ link: String, at now: TimeInterval) -> Bool {
    if let last = last, last.link == link, now - last.at < Self.time { return false }
    last = (link, now)
    return true
  }
}
