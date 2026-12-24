// SPDX-License-Identifier: MPL-2.0
import Flutter
import UIKit

/// One line of the menus as Flutter describes them (`PlatformMenuBar`).
struct AppMenuEntry: Equatable {
  /// What Dart knows the item by; a new one with every set of menus.
  let id: Int
  let label: String
  let enabled: Bool
  /// Which menu of the system a top menu belongs to (AppMenuRole in Dart).
  let role: String?
  let input: String?
  let modifiers: UIKeyModifierFlags
  let isDivider: Bool
  /// Nil: a command, not a menu.
  let children: [AppMenuEntry]?

  init?(_ map: [String: Any]) {
    guard let id = (map["id"] as? NSNumber)?.intValue else { return nil }
    self.id = id
    label = map["label"] as? String ?? ""
    enabled = map["enabled"] as? Bool ?? false
    role = map["role"] as? String
    isDivider = map["isDivider"] as? Bool ?? false
    children = (map["children"] as? [[String: Any]])?.compactMap(AppMenuEntry.init)
    input =
      (map["shortcutTrigger"] as? NSNumber).flatMap { Self.input(key: $0.int64Value) }
      ?? map["shortcutCharacter"] as? String
    modifiers = Self.modifiers((map["shortcutModifiers"] as? NSNumber)?.intValue ?? 0)
  }

  /// A logical key of Flutter as the input of a `UIKeyCommand`.
  static func input(key: Int64) -> String? {
    switch key {
    case 0x1_0000_0301: return UIKeyCommand.inputDownArrow
    case 0x1_0000_0302: return UIKeyCommand.inputLeftArrow
    case 0x1_0000_0303: return UIKeyCommand.inputRightArrow
    case 0x1_0000_0304: return UIKeyCommand.inputUpArrow
    case 0x1_0000_001B: return UIKeyCommand.inputEscape
    case 0x1_0000_000D: return "\r"
    // Printable keys are their character.
    case 0x20...0x10FFFF:
      return Unicode.Scalar(UInt32(key)).map { String(Character($0)).lowercased() }
    default: return nil
    }
  }

  static func modifiers(_ bits: Int) -> UIKeyModifierFlags {
    var flags: UIKeyModifierFlags = []
    if bits & 1 != 0 { flags.insert(.command) }
    if bits & 2 != 0 { flags.insert(.shift) }
    if bits & 4 != 0 { flags.insert(.alternate) }
    if bits & 8 != 0 { flags.insert(.control) }
    return flags
  }
}

/// UI-081 (ADR-NNNN): the menu bar of iPadOS and the list of shortcuts while ⌘
/// is held. The iOS engine of Flutter draws no menus, so Dart sends the ones of
/// macOS (lib/platform/app_menu.dart) on a channel of our own, in the format of
/// `flutter/menu`, and they go into the menus of the system here.
@MainActor
final class AppMenu {
  static let shared = AppMenu()

  private(set) var menus: [AppMenuEntry] = []
  /// Commands by their place and label: ids are new with every update, while a
  /// command UIKit already shows keeps its property list.
  private var commands: [String: AppMenuEntry] = [:]
  private var channel: FlutterMethodChannel?

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "app.kinolune/menu", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "Menu.setMenus" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(nil)
      guard let self else { return }
      if self.set(call.arguments) {
        UIMenuSystem.main.setNeedsRebuild()
      } else {
        UIMenuSystem.main.setNeedsRevalidate()
      }
    }
    self.channel = channel
  }

  /// Takes the menus of the window `0`. Returns whether anything but what is
  /// greyed out changed: only then the system builds its menus again.
  func set(_ arguments: Any?) -> Bool {
    let windows = arguments as? [String: Any]
    let before = shape(of: menus)
    menus = (windows?["0"] as? [[String: Any]])?.compactMap(AppMenuEntry.init) ?? []
    commands = [:]
    walk(menus) { key, entry in
      if entry.children == nil && !entry.isDivider { commands[key] = entry }
    }
    return shape(of: menus) != before
  }

  private func shape(of menus: [AppMenuEntry]) -> [String] {
    var lines: [String] = []
    walk(menus) { key, entry in
      lines.append(
        "\(key)|\(entry.role ?? "")|\(entry.input ?? "")|\(entry.modifiers.rawValue)")
    }
    return lines
  }

  private func walk(
    _ entries: [AppMenuEntry], at path: String = "", _ visit: (String, AppMenuEntry) -> Void
  ) {
    for (index, entry) in entries.enumerated() {
      let place = "\(path)\(index)"
      visit("\(place) \(entry.label)", entry)
      walk(entry.children ?? [], at: "\(place).", visit)
    }
  }

  // MARK: - UIKit

  func build(with builder: any UIMenuBuilder) {
    guard builder.system == .main, !menus.isEmpty else { return }
    // The system's own items with the same keys (⌘F, ⌘P, ⌘O, ⌘,), and the
    // text styles: the app has no such documents.
    for taken: UIMenu.Identifier in [.find, .print, .open, .format, .about, .preferences]
    where builder.menu(for: taken) != nil {
      builder.remove(menu: taken)
    }
    for (index, menu) in menus.enumerated() {
      let groups = elements(of: menu.children ?? [], at: "\(index).")
      if groups.isEmpty { continue }
      let id = UIMenu.Identifier("app.kinolune.menu.\(menu.role ?? String(index))")
      if let parent = Self.parent(menu.role), builder.menu(for: parent) != nil {
        builder.insertChild(
          UIMenu(title: "", identifier: id, options: .displayInline, children: groups),
          atStartOfMenu: parent)
      } else {
        let own = UIMenu(title: menu.label, identifier: id, children: groups)
        if builder.menu(for: .view) != nil {
          builder.insertSibling(own, afterMenu: .view)
        } else {
          builder.insertChild(own, atEndOfMenu: .root)
        }
      }
    }
  }

  /// The menu of the system that ours goes into; nil: a menu of its own.
  static func parent(_ role: String?) -> UIMenu.Identifier? {
    switch role {
    case "app": return .application
    case "file": return .file
    case "view": return .view
    case "window": return .window
    case "help": return .help
    default: return nil
    }
  }

  /// The groups between the dividers, each with a line around it.
  func elements(of entries: [AppMenuEntry], at path: String) -> [UIMenuElement] {
    var groups: [[UIMenuElement]] = [[]]
    for (index, entry) in entries.enumerated() {
      let place = "\(path)\(index)"
      if entry.isDivider {
        groups.append([])
      } else if let children = entry.children {
        groups[groups.count - 1].append(
          UIMenu(title: entry.label, children: elements(of: children, at: "\(place).")))
      } else {
        groups[groups.count - 1].append(command(entry, key: "\(place) \(entry.label)"))
      }
    }
    return groups.filter { !$0.isEmpty }.map {
      UIMenu(title: "", options: .displayInline, children: $0)
    }
  }

  private func command(_ entry: AppMenuEntry, key: String) -> UICommand {
    let action = #selector(AppDelegate.runAppMenuCommand(_:))
    let attributes: UIMenuElement.Attributes = entry.enabled ? [] : .disabled
    guard let input = entry.input else {
      return UICommand(
        title: entry.label, action: action, propertyList: key, attributes: attributes)
    }
    return UIKeyCommand(
      title: entry.label, action: action, input: input, modifierFlags: entry.modifiers,
      propertyList: key, attributes: attributes)
  }

  /// What [command] is now, if it is one of ours.
  func entry(for command: UICommand) -> AppMenuEntry? {
    guard command.action == #selector(AppDelegate.runAppMenuCommand(_:)),
      let key = command.propertyList as? String
    else { return nil }
    return commands[key]
  }

  /// Greys [command] out, or not, as Dart last said.
  func validate(_ command: UICommand) {
    guard command.action == #selector(AppDelegate.runAppMenuCommand(_:)) else { return }
    if entry(for: command)?.enabled == true {
      command.attributes.remove(.disabled)
    } else {
      command.attributes.insert(.disabled)
    }
  }

  func run(_ command: UICommand) {
    guard let entry = entry(for: command), entry.enabled else { return }
    channel?.invokeMethod("Menu.selectedCallback", arguments: entry.id)
  }
}

extension AppDelegate {
  /// Any command of the menus; its property list says which.
  @objc func runAppMenuCommand(_ command: UICommand) {
    AppMenu.shared.run(command)
  }
}
