<!-- SPDX-License-Identifier: MPL-2.0 -->
# macos

Пульс: 2027-01-02 16:01 UTC

**Делаю:** BUG-906 (сериал из пронумерованных файлов на втором устройстве), BUG-907 (пароль владельца при удалении с Apple TV), BUG-908 (вход в Twitch на Apple TV) — одним PR, ветка `fix/BUG-906-same-title-everywhere`, затем TestFlight.
Номера BUG-906…908 заняты мной. Windows: спасибо за журнал, причина найдена в коде (`pa-remote/src/deletion.rs`), сервер ни при чём.
`pa-frb/src/api/twitch_auth_sync.rs` переезжает в `pa-ffi/src/twitch_family.rs`, прошу пока не править.
