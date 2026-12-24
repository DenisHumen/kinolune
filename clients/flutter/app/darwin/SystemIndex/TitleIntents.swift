// SPDX-License-Identifier: MPL-2.0
// UI-077 (ADR-NNNN): what Siri and Shortcuts can do in Kinolune. The titles
// come from the catalog, so a question needs no Dart; the work itself is a
// `kinolune://` link, which opens the app and waits behind its locks.
import AppIntents
import Foundation

@available(iOS 16.0, macOS 13.0, *)
struct TitleEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Film or Show"
  static let defaultQuery = TitleQuery()

  let id: String
  let title: String
  let details: String
  let poster: Data?

  init(_ title: CatalogTitle, poster: Data?) {
    id = title.id
    self.title = title.title
    details = title.details
    self.poster = poster
  }

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(
      title: "\(title)", subtitle: "\(details)",
      image: poster.map { DisplayRepresentation.Image(data: $0) })
  }
}

@available(iOS 18.0, macOS 15.0, *)
extension TitleEntity: IndexedEntity {}

@available(iOS 16.0, macOS 13.0, *)
struct TitleQuery: EntityStringQuery {
  func entities(for identifiers: [String]) async throws -> [TitleEntity] {
    Self.entities(TitleStore.shared) { catalog in identifiers.compactMap { catalog.titles[$0] } }
  }

  func entities(matching string: String) async throws -> [TitleEntity] {
    Self.entities(TitleStore.shared) { $0.search(string) }
  }

  func suggestedEntities() async throws -> [TitleEntity] {
    Self.entities(TitleStore.shared) { catalog in
      catalog.suggested.compactMap { catalog.titles[$0] }
    }
  }

  static func entities(
    _ store: TitleStore, _ pick: (TitleCatalog) -> [CatalogTitle]
  ) -> [TitleEntity] {
    guard let catalog = store.read() else { return [] }
    return pick(catalog).map {
      TitleEntity($0, poster: $0.art == nil ? nil : store.poster($0.id))
    }
  }
}

@available(iOS 16.0, macOS 13.0, *)
struct ContinueWatchingIntent: AppIntent {
  static let title: LocalizedStringResource = "Continue Watching"
  static let openAppWhenRun = true
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

  @MainActor
  func perform() async throws -> some IntentResult {
    SystemLink.open(SystemLink.resume)
    return .result()
  }
}

@available(iOS 16.0, macOS 13.0, *)
struct PlayTitleIntent: AppIntent {
  static let title: LocalizedStringResource = "Play a Title"
  static let openAppWhenRun = true
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

  @Parameter(title: "Title", requestValueDialog: "What do you want to watch?")
  var target: TitleEntity

  static var parameterSummary: some ParameterSummary { Summary("Play \(\.$target)") }

  @MainActor
  func perform() async throws -> some IntentResult {
    SystemLink.open(SystemLink.play(target.id))
    return .result()
  }
}

@available(iOS 16.0, macOS 13.0, *)
struct OpenTitleIntent: OpenIntent {
  static let title: LocalizedStringResource = "Open a Title"
  static let openAppWhenRun = true
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

  @Parameter(title: "Title", requestValueDialog: "What do you want to open?")
  var target: TitleEntity

  static var parameterSummary: some ParameterSummary { Summary("Open \(\.$target)") }

  @MainActor
  func perform() async throws -> some IntentResult {
    SystemLink.open(SystemLink.item(target.id))
    return .result()
  }
}

@available(iOS 16.0, macOS 13.0, *)
struct SearchLibraryIntent: AppIntent {
  static let title: LocalizedStringResource = "Search the Library"
  static let openAppWhenRun = true
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

  @Parameter(title: "Text", requestValueDialog: "What do you want to find?")
  var query: String

  static var parameterSummary: some ParameterSummary { Summary("Find \(\.$query)") }

  @MainActor
  func perform() async throws -> some IntentResult {
    SystemLink.open(SystemLink.search(query))
    return .result()
  }
}

/// The phrases in other languages are in AppShortcuts.strings.
@available(iOS 16.0, macOS 13.0, *)
struct KinoluneShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: ContinueWatchingIntent(),
      phrases: [
        "Continue watching in \(.applicationName)",
        "Continue in \(.applicationName)",
        "Resume \(.applicationName)",
      ],
      shortTitle: "Continue Watching",
      systemImageName: "play.circle")
    AppShortcut(
      intent: PlayTitleIntent(),
      phrases: [
        "Play \(\.$target) in \(.applicationName)",
        "Watch \(\.$target) in \(.applicationName)",
        "Play something in \(.applicationName)",
      ],
      shortTitle: "Play a Title",
      systemImageName: "play.rectangle")
    AppShortcut(
      intent: OpenTitleIntent(),
      phrases: [
        "Open \(\.$target) in \(.applicationName)",
        "Show \(\.$target) in \(.applicationName)",
      ],
      shortTitle: "Open a Title",
      systemImageName: "film")
    AppShortcut(
      intent: SearchLibraryIntent(),
      phrases: [
        "Search in \(.applicationName)",
        "Search \(.applicationName)",
        "Find a film in \(.applicationName)",
      ],
      shortTitle: "Search the Library",
      systemImageName: "magnifyingglass")
  }
}
