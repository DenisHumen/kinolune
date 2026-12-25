<!-- SPDX-License-Identifier: MPL-2.0 -->

# WatchApp — Kinolune на Apple Watch (EXT-002, EXT-005, EXT-003)

Показывает медиатеку iPhone и включает фильм на любом устройстве семьи: телевизоре, компьютере, планшете или самом iPhone. Пока фильм идёт, часы — его пульт. Сами часы ничего не играют и в сеть не ходят, единственный источник — iPhone рядом.

Решения и ограничения watchOS — ADR-NNNN о [пульте](../../../docs/adr/NNNN-watch-remote-through-the-phone.md) и о [медиатеке](../../../docs/adr/NNNN-watch-library.md); точные слова между частями — [контракт](../../../docs/design/watch/contract.md); вид экранов — [макеты](../../../docs/design/watch/mockups.html).

```text
часы (WatchApp) ── WatchConnectivity ── iPhone (WatchBridge.swift → watch_remote.dart, watch_library.dart) ── pa-sync `remote` ── плеер
```

- `WatchRemoteKit/` — SwiftPM-пакет без экранов: `WatchWire.swift` и `WatchLibraryWire.swift` (слова между часами и iPhone; компилируются и в iPhone-приложение, поэтому стороны не расходятся), `WatchRemote.swift` (пульт), `WatchLibrary.swift` (медиатека и запуск), `WatchCache.swift` (что остаётся на часах).
- `Widget/` — «сейчас играет» на циферблате и в стопке (цель `WatchNow`). Только читает запись `now.json`, которую приложение кладёт в App Group (`WatchNow.swift`). В сборке без подписи App Group нет, и виджет показывает «Пульт».
- `Sources/` — экраны SwiftUI. `NoticeTaps` открывает тайтл по касанию уведомления; кнопки уведомлений выполняет iPhone. `RootScreen` держит навигацию и опрос, `Router` — где находится человек и когда пульт открывается сам, `TitleModel` — тайтл, его серии и выбранное устройство, `WatchLink` — WCSession.
- `Tests/` — XCTest внутри приложения: строки трёх языков, навигация, страницы списков, выдуманный iPhone.
- `Resources/` — строки en, ru, uk, иконка (копия из `design/brand/export`, `npm run brand:apply`) и `PrivacyInfo.xcprivacy`. Манифест говорит, что приложение ничего не собирает и не читает `UserDefaults` и даты файлов: добавили такой вызов — добавьте причину.
- `project.yml` — проект для XcodeGen; `WatchApp.xcodeproj`, `Info.plist` и `*.entitlements` не коммитятся.

## Правила экранов

- Картинка главная, на странице одна белая кнопка; двойное касание пальцами делает то же, что она.
- Название пишем на широком кадре (на нём текста нет) и на плитке без постера. На постере оно уже есть, поэтому там его читает только VoiceOver.
- Колёсико листает списки, на пульте — громкость. На маленьких часах и с крупным текстом пульт уменьшает клавиши, остальные страницы прокручиваются.
- Текст на экране — одна короткая строка; новая строка сразу на трёх языках.

## Сборка и тесты

```sh
just apple watch-test       # swift test пакета, часы не нужны
just apple watch-build      # симулятор часов, без подписи
just apple watch-app-test   # Tests/ внутри приложения на симуляторе; другие часы — первым аргументом, по имени
```

То же делает job `watchapp` в `.github/workflows/apple-core.yml`.

Нужен Xcode с платформой watchOS.

## Экраны без iPhone

Только Debug: выдуманные тайтлы, картинки рисует код.

```sh
xcrun simctl launch --terminate-running-process <часы> app.kinolune.watchkitapp -WatchFixture title -AppleLanguages '(ru)'
```

| Что | `-WatchFixture` |
|---|---|
| Главная: недосмотренное; только разделы; «Сейчас играет»; пусто | `home`, `menu`, `now`, `empty` |
| Раздел: постеры; без картинок; пусто | `films`, `tiles`, `nothing` |
| Поиск; ничего не найдено | `search`, `search-none` |
| Страница сериала, фильма; серии, сезоны | `title`, `movie`, `episodes`, `seasons` |
| Где играть; с «Не дома»; никого нет | `devices`, `devices-away`, `none` |
| Запуск: ждёт; пять отказов; до пульта | `start`, `fail-file`, `fail-open`, `fail-there`, `fail-off`, `fail-silent`, `play` |
| Пульт; громкость; другое устройство | `playing`, `volume`, `remote-devices` |
| iPhone: далеко; молчит; старый; под замком; ещё не ответил | `away`, `closed`, `old`, `locked`, `connecting` |

Симулятор часов без пары с iPhone не проверяет WatchConnectivity, диктовку и скорость: настоящая проверка — `docs/checks/ios/EXT-002.md` и `docs/checks/ios/EXT-005.md`.

## В составе iPhone-приложения

Часы — отдельный проект и не цель `Runner.xcodeproj`. В готовое приложение их кладёт `packaging/app/ios/embed-watch.sh`; причина — в ADR о пульте.
