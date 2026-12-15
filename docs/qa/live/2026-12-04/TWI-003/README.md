<!-- SPDX-License-Identifier: MPL-2.0 -->

# TWI-003 / TWI-020 — живые запросы без integrity, 2026-12-04

Сервер сборки, `main` 490d8b6, флейвор full, без входа в Twitch, публичный client id из `config/remote-config.json` (serial 3).

1. Ночная канарейка TWI-020 в GitHub Actions (`twitch-canary.yml`, расписание) 2026-12-04 в 03:42 UTC — зелёная.
2. `twitch_canary` вручную: `live`, `vod`, `chapters`, `video_metadata`, `chat_replay` — ok; `panels` — skip
   (нет хэша в конфиге). Ошибок `integrity_required` нет.
3. `twitch_canary --break-hash PlaybackAccessToken`: `live` и `vod` → `gql_hash_invalid`;
   `twitch_canary_issue.py --dry-run` собирает заголовок «Канарейка Twitch (учебная проверка, --break-hash
   PlaybackAccessToken): gql_hash_invalid» и таблицу проверок. Issue на GitHub не открывался
   (`gh workflow run … -f break_hash=…` — решение владельца).
4. Прототип `pa_twitch::public` (`PublicClient::channels`, обычный GQL-запрос `users(logins:)`, флаг
   `twitch.public_gql` включён во временной копии конфига): 5 логинов одним запросом за ~0,4 с, без integrity —
   `user_id`, имя, аватар, статус эфира (зрители, категория) для четырёх каналов; несуществующий логин → «нет такого».

Осталось для галочки TWI-003: стоимость `channel.chat.message` и лимит Helix после регистрации client id (нужен владелец).
