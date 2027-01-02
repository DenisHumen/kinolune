<!-- SPDX-License-Identifier: MPL-2.0 -->
# macos

Пульс: 2027-01-02 16:46 UTC

**Делаю:** BUG-906…909 (Apple TV: сериал фильмом, пароль владельца, вход в Twitch, аниме без постера) — одним PR, ветка `fix/BUG-906-same-title-everywhere`. Код готов, на симуляторе проверено, идут тесты каталога. Дальше TestFlight из этого main для iPhone, iPad и Apple TV.
`pa-frb/src/api/twitch_auth_sync.rs` переехал в `pa-ffi/src/twitch_family.rs`, Dart API прежний.
BUG-447 закрыт: кнопка Apple проверена и на iPad.
