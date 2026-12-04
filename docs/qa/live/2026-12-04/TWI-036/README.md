<!-- SPDX-License-Identifier: MPL-2.0 -->

# TWI-036 (Linux) — клип в WebKitGTK, живая проверка 2026-12-04

В приложении без входа в Twitch вкладка «Клипы» пуста: клипы канала приходят только из Helix, а для Helix
нужен вход (на сервере сборки нет client id и аккаунта — нужен владелец). Поэтому проверена сама страница клипа
приложения: HTML `twitchClipHtml` из `lib/screens/twitch/channel/clip_player.dart` (вырезан из исходника как есть),
загруженный в системный WebKitGTK 2.52.6 с тем же базовым адресом (`parent` — домен проекта) и
`media_playback_requires_user_gesture = false`, как в `linux/runner/twitch_webview.cc`.
Стенд: Ubuntu 24.04, headless sway (Wayland), публичный клип PGL длиной 60 с.

Итог: Twitch принимает `parent`, клип запускается сам и идёт (таймер раунда 01:22 → 01:06 между снимками 16 и 32 с).
В консоли — только отказы Permission Policy для камеры/микрофона во фрейме защиты Twitch, на воспроизведение не влияют.

Не проверено: клип из вкладки «Клипы» в самом приложении (нужен вход владельца), Windows (WebView2).
