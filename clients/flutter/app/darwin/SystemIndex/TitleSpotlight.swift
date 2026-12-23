// SPDX-License-Identifier: MPL-2.0
// UI-077 (ADR-NNNN): the titles of the catalog in Spotlight.
import AppIntents
import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

/// What the bridge needs of Spotlight; a test has its own.
protocol TitleIndex {
  func put(_ titles: [CatalogTitle], poster: (String) -> Data?) throws
  func remove(_ ids: [String]) throws
  func clear() throws
}

/// The calls wait for the answer of Spotlight: only off the main thread.
struct TitleSpotlight: TitleIndex {
  static let domain = "library"
  static let activityType = CSSearchableItemActionType
  static let activityID = CSSearchableItemActivityIdentifier

  struct Unanswered: Error {}

  func put(_ titles: [CatalogTitle], poster: (String) -> Data?) throws {
    guard CSSearchableIndex.isIndexingAvailable(), !titles.isEmpty else { return }
    let items = titles.map { Self.item($0, poster: $0.art == nil ? nil : poster($0.id)) }
    try wait { CSSearchableIndex.default().indexSearchableItems(items, completionHandler: $0) }
  }

  func remove(_ ids: [String]) throws {
    guard CSSearchableIndex.isIndexingAvailable(), !ids.isEmpty else { return }
    try wait {
      CSSearchableIndex.default().deleteSearchableItems(
        withIdentifiers: ids, completionHandler: $0)
    }
  }

  func clear() throws {
    guard CSSearchableIndex.isIndexingAvailable() else { return }
    try wait {
      CSSearchableIndex.default().deleteSearchableItems(
        withDomainIdentifiers: [Self.domain], completionHandler: $0)
    }
  }

  static func item(_ title: CatalogTitle, poster: Data?) -> CSSearchableItem {
    let attributes = CSSearchableItemAttributeSet(contentType: .movie)
    attributes.title = title.title
    attributes.displayName = title.title
    attributes.contentDescription = title.details
    if let original = title.original { attributes.alternateNames = [original] }
    attributes.thumbnailData = poster
    let item = CSSearchableItem(
      uniqueIdentifier: title.id, domainIdentifier: domain, attributeSet: attributes)
    // The library says when a title goes, not the calendar (a month).
    item.expirationDate = .distantFuture
    if #available(iOS 18.0, macOS 15.0, *) {
      item.associateAppEntity(TitleEntity(title, poster: poster))
    }
    return item
  }

  private func wait(_ call: (@escaping (Error?) -> Void) -> Void) throws {
    let done = DispatchSemaphore(value: 0)
    let answer = Answer()
    call { error in
      answer.error = error
      done.signal()
    }
    guard done.wait(timeout: .now() + 20) == .success else { throw Unanswered() }
    if let error = answer.error { throw error }
  }

  private final class Answer: @unchecked Sendable { var error: Error? }
}
