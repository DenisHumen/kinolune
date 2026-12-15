<!-- SPDX-License-Identifier: MPL-2.0 -->

# TV-011 — профили, PIN, настройки и «Состояние» на tvOS (проверка 2026-12-08, симулятор)

Симулятор Apple TV 4K (3rd generation), tvOS 27.2, debug-сборка ветки `feat/TV-011-tvos-profiles-settings`
(ядро — `build-xcframework.sh --debug tvos-sim`).

Снимки — вложения XCUITest `ProfileUITests` на выдуманной семье и библиотеке (`-fixture-library -fixture-profiles`:
«Parent» с PIN, «Guest» без PIN, «Kid» 12+; «Sample Movie N»), уменьшены до 1920×1080. Личной библиотеки на них нет.

| Снимок | Что видно |
|---|---|
| `profile-picker.png` | «Who's Watching?» при запуске: аватары-карточки, замок у профиля с PIN, «Kid · 12+» |
| `pin-pad.png` | PIN-пад 3×4 для пульта: «Enter the PIN of Parent», OK недоступна до 4 цифр |
| `pin-wrong.png` | выход из детского профиля: PIN ребёнка не подходит как PIN родителя — «Wrong PIN.» |
| `pin-locked.png` | после 5 неверных PIN — обратный отсчёт, пад ничего не проверяет |
| `settings-locked.png` | «Настройки» детского профиля закрыты PIN-падом родителя |
| `settings-unlocked.png` | после PIN родителя: Profile (Switch Profile, выбор при запуске, App Lock), About, Status |
| `status.png` | «Состояние» (начало списка): версии, путь к базе, счётчики профиля, последнее сканирование; ниже — профиль и источники |

Сценарии (все пультом, без клавиатуры): вход в детский профиль без PIN; выход из него только по PIN родителя;
Menu на PIN-паде — назад к выбору; профиль родителя спрашивает свой PIN; замок «Настроек» детского профиля
и его возврат после ухода из вкладки; блокировка после 5 ошибок; App Lock при запуске; экран «Состояние».
