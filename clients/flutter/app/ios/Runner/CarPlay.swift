// SPDX-License-Identifier: MPL-2.0
import CarPlay
import Flutter
import MediaPlayer
import UIKit

/// The scene of the car's screen (Info.plist, the CarPlay role). iOS connects
/// it only in a build with the entitlement `com.apple.developer.carplay-audio`.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
  // The selectors are written out: a method with another name would only be
  // ignored, as every method of the protocol is optional.
  @objc(templateApplicationScene:didConnectInterfaceController:)
  func templateApplicationScene(
    _ templateApplicationScene: CPTemplateApplicationScene,
    didConnect interfaceController: CPInterfaceController
  ) {
    CarScreen.shared.connect(interfaceController)
  }

  @objc(templateApplicationScene:didDisconnectInterfaceController:)
  func templateApplicationScene(
    _ templateApplicationScene: CPTemplateApplicationScene,
    didDisconnectInterfaceController interfaceController: CPInterfaceController
  ) {
    CarScreen.shared.disconnect()
  }
}

/// MUS-014 (ADR-NNNN): the music library in the car. The lists come from Dart
/// on the channel `app.kinolune/carplay` (lib/platform/carplay.dart): it knows
/// the library, the profile and the lock. Now Playing and its buttons are the
/// system's, on top of pa_media_session (MUS-007).
@MainActor
final class CarScreen: NSObject {
  static let shared = CarScreen()

  private var channel: FlutterMethodChannel?
  /// Dart has set its handler: a message sent before is dropped.
  private var dartListens = false
  private var interface: CPInterfaceController?
  private var playing = CarPlayPlaying()

  /// The tabs on the screen; nil while there is a message instead.
  private var tabs: CPTabBarTemplate?
  /// The last question about the root: older answers do not count.
  private var asked = 0
  /// Now Playing was in front when the root was replaced: it comes back over
  /// the last of the new roots (a lock replaces it twice in a row).
  private var backToNowPlaying = false
  private var roots = 0

  private let covers = NSCache<NSString, UIImage>()
  /// Rows that wait for a cover, by its address.
  private var waiting: [String: [CPListItem]] = [:]
  private var queue: [String] = []
  private var loading = 0
  private static let atOnce = 4

  func attach(_ messenger: FlutterBinaryMessenger) {
    dartListens = false
    loading = 0
    let channel = FlutterMethodChannel(name: "app.kinolune/carplay", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "ready":
        self?.dartListens = true
        self?.load(reset: true)
      case "changed":
        let args = call.arguments as? [String: Any]
        self?.load(reset: args?["reset"] as? Bool ?? false)
      case "playing":
        self?.show(CarPlayPlaying(call.arguments))
      default:
        result(FlutterMethodNotImplemented)
        return
      }
      result(nil)
    }
    self.channel = channel
  }

  // MARK: - The car comes and goes

  func connect(_ interface: CPInterfaceController) {
    self.interface = interface
    setUpNowPlaying()
    setRoot(message(nil))
    AppEngine.shared.carConnected()
    load(reset: true)
  }

  func disconnect() {
    asked += 1
    interface = nil
    tabs = nil
    backToNowPlaying = false
    waiting = [:]
    queue = []
    covers.removeAllObjects()
    if dartListens { channel?.invokeMethod("disconnect", arguments: nil) }
    AppEngine.shared.carDisconnected()
  }

  // MARK: - The root

  /// Asks for the tabs. `reset`: what is open may not stay (a lock, another
  /// profile), otherwise the open lists only get their new rows.
  private func load(reset: Bool) {
    guard interface != nil, dartListens, let channel else { return }
    asked += 1
    let question = asked
    let maxTabs = CPTabBarTemplate.maximumTabCount
    let maxItems = Int(CPListTemplate.maximumItemCount)
    if reset, tabs != nil {
      // Off the screen now, not when the answer comes.
      setRoot(message(nil))
    }
    channel.invokeMethod("root", arguments: ["tabs": maxTabs, "items": maxItems]) {
      [weak self] answer in
      guard let self, self.asked == question, self.interface != nil else { return }
      switch CarPlayRoot(answer, tabs: maxTabs, items: maxItems) {
      case .loading:
        self.setRoot(self.message(nil))
      case .message(let text):
        self.setRoot(self.message(text))
      case .tabs(let pages):
        self.show(pages)
      }
    }
  }

  private func show(_ pages: [CarPlayPage]) {
    if let tabs {
      let open = tabs.templates.compactMap { $0 as? CPListTemplate }
      if open.compactMap({ $0.userInfo as? String }) == pages.map(\.id) {
        for (template, page) in zip(open, pages) { fill(template, page) }
        reloadOpenPages()
        return
      }
    }
    let lists = pages.map { page in
      let template = CPListTemplate(title: page.title, sections: [])
      template.userInfo = page.id
      template.tabTitle = page.title
      template.tabImage = UIImage(systemName: Self.symbol(page.id))
      return template
    }
    let bar = CPTabBarTemplate(templates: lists)
    setRoot(bar)
    tabs = bar
    // After the root: it lets go of the covers the old rows waited for.
    for (template, page) in zip(lists, pages) { fill(template, page) }
  }

  private static func symbol(_ page: String) -> String {
    switch page {
    case "recent": return "clock"
    case "albums": return "square.stack"
    case "artists": return "music.mic"
    case "playlists": return "music.note.list"
    default: return "heart"
    }
  }

  /// A list with one line, or with none while Dart starts.
  private func message(_ text: String?) -> CPListTemplate {
    let template = CPListTemplate(title: "Kinolune", sections: [])
    if let text {
      template.emptyViewTitleVariants = [text]
    } else if #available(iOS 18.4, *) {
      template.showsSpinnerWhileEmpty = true
    }
    return template
  }

  /// Replaces everything on the screen; Now Playing stays in front if it was.
  private func setRoot(_ template: CPTemplate) {
    guard let interface else { return }
    tabs = nil
    waiting = [:]
    queue = []
    if interface.topTemplate is CPNowPlayingTemplate { backToNowPlaying = true }
    roots += 1
    let root = roots
    interface.setRootTemplate(template, animated: false) { [weak self] done, error in
      if !done { NSLog("CarPlay: no root: %@", "\(String(describing: error))") }
      DispatchQueue.main.async { self?.rootIsSet(root) }
    }
  }

  private func rootIsSet(_ root: Int) {
    guard root == roots, backToNowPlaying else { return }
    backToNowPlaying = false
    showNowPlaying()
  }

  // MARK: - Lists

  private var openPages: [CPListTemplate] {
    (interface?.templates ?? []).compactMap { $0 as? CPListTemplate }
      .filter { $0.userInfo is String }
  }

  private func reloadOpenPages() {
    for template in openPages { load(template) }
  }

  private func load(_ template: CPListTemplate) {
    guard let channel, let id = template.userInfo as? String else { return }
    let limit = Int(CPListTemplate.maximumItemCount)
    channel.invokeMethod("page", arguments: ["id": id, "items": limit]) {
      [weak self, weak template] answer in
      guard let self, let template, self.interface != nil else { return }
      if let page = CarPlayPage(answer, limit: limit) {
        self.fill(template, page)
      } else {
        // The album or playlist is gone.
        template.updateSections([])
      }
    }
  }

  private func fill(_ template: CPListTemplate, _ page: CarPlayPage) {
    template.emptyViewTitleVariants = [page.empty]
    let rows = page.items.map { row($0, page: page.id) }
    template.updateSections(rows.isEmpty ? [] : [CPListSection(items: rows)])
    if #available(iOS 18.4, *) { template.showsSpinnerWhileEmpty = false }
  }

  private func row(_ item: CarPlayItem, page: String) -> CPListItem {
    let image: UIImage?
    switch item.kind {
    case .shuffle: image = UIImage(systemName: "shuffle")
    case .track where item.art == nil: image = nil
    case .page, .track: image = item.art.flatMap { covers.object(forKey: $0 as NSString) }
    }
    let row = CPListItem(
      text: item.title, detailText: item.subtitle, image: image, accessoryImage: nil,
      accessoryType: item.kind == .page ? .disclosureIndicator : .none)
    row.userInfo = item.track
    row.isPlaying = playing.marks(item.track)
    row.handler = { [weak self] _, done in
      guard let self else { return done() }
      self.select(item, page: page, done)
    }
    if let art = item.art, image == nil {
      row.setImage(UIImage(systemName: "music.note"))
      wantCover(art, row)
    }
    return row
  }

  private func select(_ item: CarPlayItem, page: String, _ done: @escaping () -> Void) {
    guard let interface, let channel else { return done() }
    if item.kind == .page {
      guard CarPlayStack.canPush(on: interface.templates.count) else { return done() }
      let template = CPListTemplate(title: item.title, sections: [])
      template.userInfo = item.id
      if #available(iOS 18.4, *) { template.showsSpinnerWhileEmpty = true }
      interface.pushTemplate(template, animated: true) { _, error in
        if let error { NSLog("CarPlay: no page: %@", "\(error)") }
        done()
      }
      load(template)
      return
    }
    channel.invokeMethod("play", arguments: ["page": page, "item": item.id]) {
      [weak self] answer in
      if answer as? Bool == true { self?.showNowPlaying() }
      done()
    }
  }

  // MARK: - Now Playing

  private func setUpNowPlaying() {
    CPNowPlayingTemplate.shared.updateNowPlayingButtons([
      CPNowPlayingShuffleButton { [weak self] _ in self?.send("shuffle") },
      CPNowPlayingRepeatButton { [weak self] _ in self?.send("repeat") },
    ])
  }

  private func send(_ method: String) {
    if dartListens { channel?.invokeMethod(method, arguments: nil) }
  }

  private func showNowPlaying() {
    guard let interface else { return }
    let open = interface.templates
    if open.last is CPNowPlayingTemplate { return }
    let shared = CPNowPlayingTemplate.shared
    let failed: (Error?) -> Void = {
      if let error = $0 { NSLog("CarPlay: no Now Playing: %@", "\(error)") }
    }
    if open.contains(where: { $0 is CPNowPlayingTemplate }) {
      interface.pop(to: shared, animated: true) { _, error in failed(error) }
    } else if CarPlayStack.canPush(on: open.count) {
      interface.pushTemplate(shared, animated: true) { _, error in failed(error) }
    }
  }

  private func show(_ now: CarPlayPlaying) {
    playing = now
    guard interface != nil else { return }
    // The system draws the two buttons from these.
    let center = MPRemoteCommandCenter.shared()
    center.changeShuffleModeCommand.currentShuffleType = now.shuffle ? .items : .off
    switch now.repeatMode {
    case "all": center.changeRepeatModeCommand.currentRepeatType = .all
    case "one": center.changeRepeatModeCommand.currentRepeatType = .one
    default: center.changeRepeatModeCommand.currentRepeatType = .off
    }
    let lists = (tabs?.templates ?? []).compactMap { $0 as? CPListTemplate } + openPages
    for row in lists.flatMap(\.sections).flatMap(\.items).compactMap({ $0 as? CPListItem }) {
      let mark = now.marks(row.userInfo as? String)
      if row.isPlaying != mark { row.isPlaying = mark }
    }
  }

  // MARK: - Covers

  private func wantCover(_ art: String, _ row: CPListItem) {
    if waiting[art] == nil { queue.append(art) }
    waiting[art, default: []].append(row)
    nextCovers()
  }

  /// A few at a time: a long list must not hold up a tap.
  private func nextCovers() {
    guard let interface, let channel else { return }
    let scale = max(interface.carTraitCollection.displayScale, 1)
    let side = Int((CPListItem.maximumImageSize.width * scale).rounded(.up))
    while loading < Self.atOnce, !queue.isEmpty {
      let art = queue.removeFirst()
      loading += 1
      channel.invokeMethod("cover", arguments: ["art": art, "width": side]) { [weak self] answer in
        let path = answer as? String
        let data = (answer as? FlutterStandardTypedData)?.data
        DispatchQueue.global(qos: .utility).async {
          let image = CarPlayCover.image(path: path, data: data, side: side, scale: scale)
          DispatchQueue.main.async { self?.took(image, art) }
        }
      }
    }
  }

  private func took(_ image: UIImage?, _ art: String) {
    loading = max(loading - 1, 0)
    let rows = waiting.removeValue(forKey: art) ?? []
    if let image, interface != nil {
      covers.setObject(image, forKey: art as NSString)
      for row in rows { row.setImage(image) }
    }
    nextCovers()
  }
}
