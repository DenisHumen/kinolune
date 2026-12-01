<!-- SPDX-License-Identifier: MPL-2.0 -->
# SRV-023: «Найден новый сервер» — сквозная проверка под Wayland

`e2e.sh` в контейнере с headless sway: свежий сервер `alpha-media` объявляет себя в сети контейнера, приложение закрыто, работает только агент (`kinolune --notice-agent`); `fake_shell.py` играет роль GNOME Shell (`org.freedesktop.Notifications` на D-Bus), записывает уведомление и «нажимает» его; агент запускает приложение со ссылкой `kinolune://setup?server=<id>`, приложение находит сервер по mDNS и открывает мастер настройки. Результат — `/out/notify.log` и снимок `/out/e2e-setup.png` (пример: `docs/screenshots/progress/srv-023/`).

Образ: `debian:trixie-slim` с `sway grim libgtk-3-0t64 libegl1 libgles2 libsecret-1-0 libmpv2 python3-gi dbus-x11 procps fonts-dejavu-core`; пакет приложения — `flutter build linux --release`; сервер — `cargo build -p pa-server`. Имена контейнеров и образов на общем сервере сборки — `pa-test-…`.
