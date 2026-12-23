// SPDX-License-Identifier: MPL-2.0
import Testing
import UIKit

@testable import Runner

/// UI-081: the menus of Dart as the menus of iPadOS.
@MainActor
struct AppMenuTests {
  private func item(
    _ id: Int, _ label: String, enabled: Bool = true, key: Int64? = nil, modifiers: Int = 1
  ) -> [String: Any] {
    var map: [String: Any] = ["id": id, "label": label, "enabled": enabled]
    if let key {
      map["shortcutTrigger"] = NSNumber(value: key)
      map["shortcutModifiers"] = modifiers
    }
    return map
  }

  private func menus(from id: Int = 1, canPlay: Bool = true, extra: Bool = false) -> [String: Any] {
    var playback: [[String: Any]] = [
      item(id + 1, "Play/Pause", enabled: canPlay, key: 0x70),
      ["id": id + 2, "isDivider": true],
      item(id + 3, "Next", enabled: canPlay, key: 0x1_0000_0303, modifiers: 5),
    ]
    if extra { playback.append(item(id + 4, "Previous")) }
    return [
      "0": [
        [
          "id": id, "label": "Playback", "enabled": true, "role": "playback",
          "children": playback,
        ] as [String: Any]
      ]
    ]
  }

  private func commands(_ menu: AppMenu) -> [UICommand] {
    menu.elements(of: menu.menus[0].children ?? [], at: "0.").flatMap {
      ($0 as? UIMenu)?.children.compactMap { $0 as? UICommand } ?? []
    }
  }

  @Test func keysOfFlutterAreKeysOfUIKit() {
    #expect(AppMenuEntry.input(key: 0x2C) == ",")
    #expect(AppMenuEntry.input(key: 0x66) == "f")
    #expect(AppMenuEntry.input(key: 0x1_0000_0302) == UIKeyCommand.inputLeftArrow)
    #expect(AppMenuEntry.input(key: 0x1_0000_0303) == UIKeyCommand.inputRightArrow)
    #expect(AppMenuEntry.input(key: 0x1_0000_0FFF) == nil)
    #expect(AppMenuEntry.modifiers(1) == .command)
    let all: UIKeyModifierFlags = [.command, .shift, .alternate, .control]
    #expect(AppMenuEntry.modifiers(15) == all)
  }

  @Test func groupsAndShortcuts() throws {
    let menu = AppMenu()
    #expect(menu.set(menus()))
    let groups = menu.elements(of: menu.menus[0].children ?? [], at: "0.")
    #expect(groups.count == 2)
    let all = commands(menu)
    #expect(all.map(\.title) == ["Play/Pause", "Next"])
    let next = try #require(all.last as? UIKeyCommand)
    #expect(next.input == UIKeyCommand.inputRightArrow)
    let flags: UIKeyModifierFlags = [.command, .alternate]
    #expect(next.modifierFlags == flags)
  }

  @Test func onlyAnotherMenuIsBuiltAgain() {
    let menu = AppMenu()
    #expect(menu.set(menus()))
    // New ids and greyed items: the menus stay as they are.
    #expect(!menu.set(menus(from: 100, canPlay: false)))
    #expect(menu.set(menus(from: 200, extra: true)))
    #expect(menu.set(["0": [[String: Any]]()]))
  }

  @Test func aCommandFollowsTheLastState() throws {
    let menu = AppMenu()
    _ = menu.set(menus())
    let play = try #require(commands(menu).first)
    #expect(menu.entry(for: play)?.id == 2)
    #expect(!play.attributes.contains(.disabled))

    _ = menu.set(menus(from: 100, canPlay: false))
    #expect(menu.entry(for: play)?.id == 101)
    menu.validate(play)
    #expect(play.attributes.contains(.disabled))

    _ = menu.set(menus(from: 200))
    menu.validate(play)
    #expect(!play.attributes.contains(.disabled))

    _ = menu.set(nil)
    #expect(menu.entry(for: play) == nil)
    menu.validate(play)
    #expect(play.attributes.contains(.disabled))
  }

  @Test func theSystemsOwnCommandsAreLeftAlone() {
    let copy = UICommand(title: "Copy", action: #selector(UIResponderStandardEditActions.copy(_:)))
    let menu = AppMenu()
    menu.validate(copy)
    #expect(!copy.attributes.contains(.disabled))
    #expect(menu.entry(for: copy) == nil)
  }

  @Test func rolesAreMenusOfTheSystem() {
    #expect(AppMenu.parent("app") == UIMenu.Identifier.application)
    #expect(AppMenu.parent("view") == UIMenu.Identifier.view)
    #expect(AppMenu.parent("playback") == nil)
  }

  @Test func theWindowControlsAreToldOnce() {
    let controls = WindowControls()
    #expect(!controls.set(0))
    #expect(controls.set(52))
    #expect(!controls.set(52.2))
    #expect(controls.top == 52)
  }
}
