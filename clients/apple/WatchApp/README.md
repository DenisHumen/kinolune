<!-- SPDX-License-Identifier: MPL-2.0 -->

# WatchApp — пульт на Apple Watch (EXT-002)

Управляет видео, которое играет на любом устройстве семьи: телевизоре, компьютере, планшете или самом iPhone. Решение и ограничения watchOS — ADR-NNNN ([`docs/adr/NNNN-watch-remote-through-the-phone.md`](../../../docs/adr/NNNN-watch-remote-through-the-phone.md)).

```text
часы (WatchApp) ── WatchConnectivity ── iPhone (WatchBridge.swift → watch_remote.dart) ── pa-sync `remote` ── плеер
```

- `WatchRemoteKit/` — SwiftPM-пакет без экранов: `WatchWire.swift` (слова между часами и iPhone) и `WatchRemote.swift` (состояние пульта). `WatchWire.swift` компилируется и в iPhone-приложение, поэтому стороны не расходятся.
- `Sources/` — экраны SwiftUI и `WatchLink.swift` (WCSession).
- `project.yml` — проект для XcodeGen; `WatchApp.xcodeproj` и `Info.plist` не коммитятся.
- `Resources/` — строки en, ru, uk и иконка (копия из `design/brand/export`, `npm run brand:apply`).

## Сборка и тесты

```sh
just apple watch-test    # swift test, часы не нужны
just apple watch-build   # симулятор часов, без подписи
```

Нужен Xcode с платформой watchOS. Экраны без iPhone (только Debug):

```sh
xcrun simctl launch <часы> app.kinolune.watchkitapp -WatchFixture playing   # или idle, away
```

`-WatchFixtureDevices YES` сразу открывает список устройств. Симулятор часов не блокирует сеть и без пары с iPhone не проверяет WatchConnectivity: настоящая проверка — `docs/checks/ios/EXT-002.md`.

## В составе iPhone-приложения

Часы — отдельный проект и не цель `Runner.xcodeproj`. В готовое приложение их кладёт `packaging/app/ios/embed-watch.sh`; причина — в ADR.
