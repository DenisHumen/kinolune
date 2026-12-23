// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing

@testable import Runner

/// BUG-216: the folders outside the app, over a restart.
struct FolderBookmarksTests {
  private let defaults: UserDefaults
  private let root: URL

  init() throws {
    let name = "folders-\(UUID().uuidString)"
    defaults = try #require(UserDefaults(suiteName: name))
    root = FileManager.default.temporaryDirectory
      .resolvingSymlinksInPath().appendingPathComponent(name)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("Films"), withIntermediateDirectories: true)
  }

  private var films: URL { root.appendingPathComponent("Films") }

  @Test func aFolderIsKeptForTheNextStart() {
    FolderBookmarks(defaults: defaults).keep(films)
    let next = FolderBookmarks(defaults: defaults)
    #expect(next.paths == [films.path])
    #expect(next.open().isEmpty)
  }

  @Test func aMovedFolderIsToldUntilTheAppFollows() throws {
    FolderBookmarks(defaults: defaults).keep(films)
    let moved = root.appendingPathComponent("Movies")
    try FileManager.default.moveItem(at: films, to: moved)
    for _ in 0..<2 {
      let next = FolderBookmarks(defaults: defaults)
      let answer = next.open()
      #expect(answer.count == 1)
      #expect(answer[films.path]?.hasSuffix("/Movies") == true)
    }
    let next = FolderBookmarks(defaults: defaults)
    let answer = next.open()
    next.follow(answer)
    #expect(FolderBookmarks(defaults: defaults).open().isEmpty)
  }

  /// BUG-266: the first answer may come too late for the start of the app.
  @Test func aMovedFolderIsToldAgainWhileItIsOpen() throws {
    FolderBookmarks(defaults: defaults).keep(films)
    try FileManager.default.moveItem(at: films, to: root.appendingPathComponent("Movies"))
    let bookmarks = FolderBookmarks(defaults: defaults)
    let first = bookmarks.open()
    #expect(first.count == 1)
    #expect(bookmarks.open() == first)
    bookmarks.follow(first)
    #expect(bookmarks.open().isEmpty)
  }

  /// BUG-266: open, taken away and found at another path (a drive that was
  /// connected again), all in one run of the app.
  @Test func anOpenFolderThatWentAwayIsFoundAgain() throws {
    let bookmarks = FolderBookmarks(defaults: defaults)
    bookmarks.keep(films)
    #expect(bookmarks.open().isEmpty)
    try FileManager.default.moveItem(at: films, to: root.appendingPathComponent("Movies"))
    #expect(bookmarks.open()[films.path]?.hasSuffix("/Movies") == true)
  }

  @Test func aLostFolderStaysAndAForgottenOneGoes() throws {
    let bookmarks = FolderBookmarks(defaults: defaults)
    bookmarks.keep(films)
    try FileManager.default.removeItem(at: films)
    let next = FolderBookmarks(defaults: defaults)
    #expect(next.open().isEmpty)
    #expect(next.paths == [films.path])
    next.forget(films.path)
    #expect(next.paths.isEmpty)
  }
}
