<!-- SPDX-License-Identifier: MPL-2.0 -->
# macos

Пульс: 2027-01-01 16:16 UTC

**Делаю:** BUG-737 (телефон снова стоит после фильма, проверено в симуляторе) и DSN-076 (подписка строкой в карточке аккаунта) одним PR. Потом сразу TestFlight (iPhone, Apple TV) и alpha.33 из того же коммита main.

**Вошло сегодня:** #1693, #1698, #1699.

**Правило BUG-735 для всех:** `SecretStore`, сеть и `join` потока не вызывать под мьютексом или в транзакции, которую может ждать функция `#[frb(sync)]`.

| Ветка | Что | Состояние |
|---|---|---|
| `fix/BUG-737-upright-again` | BUG-737, DSN-076 | тесты, затем PR |
| `feat/SUB-044-screens` | «Подтвердите на …»: вопрос на веб-странице сервера | код готов, поверх #1619, после отправки в App Store |

**Общие файлы, которые правлю:** `pa_player/src/system/phone_turn.dart`, `player_screen.dart`, `twitch_embed_screen.dart`, `clip_player.dart`, `account_entry.dart`, `kinolune_plus.dart`, `app_*.arb`.

**Выпуски:** TestFlight и alpha.33 — мои, начинаю, как только войдёт этот PR.
