<!-- SPDX-License-Identifier: MPL-2.0 -->
# Живые прогоны на Linux под Wayland (QA-016)

Настоящее приложение (release `flutter build linux`) в одноразовом контейнере с безголовым sway — то же, что у владельца (GNOME на Wayland), только без монитора. Для сервера сборки: там нет GTK и Wayland, всё внутри `pa-test-live-wl:1` (Dockerfile здесь). Не часть CI.

| Что | Чем |
|---|---|
| Экран | `grim` |
| Что на экране | дерево AT-SPI (то, что читает Orca) — `lq_atspi.py` |
| Нажать кнопку | действие AT-SPI по имени (`act`) — Flutter делает из него нажатие |
| Мышь | `lq_pointer.py`: виртуальная мышь wlroots, живёт всё время прогона |
| Клавиатура | `wtype`; постоянная виртуальная клавиатура запускается вместе с sway |

У безголового sway нет устройств ввода. Одноразовое устройство (`wtype`, `wlrctl`) исчезает раньше, чем GTK к нему подключится, поэтому клавиатура и мышь держатся весь прогон.

## Как пользоваться

```bash
# медиатека для проверок (каждый файл свой — для «Продолжить»)
python3 tools/qa/media/library.py --out ~/pa-build/live-media --seconds 60 --unique --clean
# приложение: в контейнере с образом этой папки (там GTK и libmpv-dev)
# версия — как у последнего релиза: без неё сборка считается 0.1.0, а для неё подписанный конфиг выключает свой плеер Twitch
CARGO_KINOLUNE_FLAVOR=full flutter build linux --release --dart-define=KINOLUNE_FLAVOR=full --dart-define=KINOLUNE_VERSION=0.1.0-alpha.30

tools/qa/linux/lq.sh start <bundle> ~/pa-build/lq-data ~/pa-build/live-media   # медиатека — /srv/media
tools/qa/linux/lq.sh tree                 # дерево
tools/qa/linux/lq.sh act "Настройки"      # нажать по имени
tools/qa/linux/lq.sh click 470 491        # мышь; right, side (назад), extra (вперёд)
tools/qa/linux/lq.sh key Tab ctrl+q F11   # клавиши
tools/qa/linux/lq.sh type "/srv/media"    # текст в поле с фокусом
tools/qa/linux/lq.sh shot shot.png
tools/qa/linux/lq.sh stop
```

- Данные приложения — в своей папке (`XDG_*` внутри неё): прогон не трогает настоящую медиатеку.
- Медиатека монтируется как `/srv/media`, чтобы на снимках не было личных путей.
- `LQ_LIBS=<кэш native_libs>/libmpv-linux-x86_64/lib` — наш libmpv и FFmpeg, как в релизе (без них файлы не анализируются: системный FFmpeg Ubuntu 24.04 — 6.x); `LQ_SYSTEM_MPV=1` — наш FFmpeg только для анализа, видео — системный libmpv; `LQ_ENV="LD_PRELOAD=…/libmpv.so.2"` — то же для бандла релиза. В образе стенда есть `libmpv-dev`: до исправления BUG-172 приложение с нашим libmpv падало на первом видео; `LQ_DOCKER_ARGS="-v /dev/null:/usr/lib/x86_64-linux-gnu/libmpv.so:ro"` прячет системный `libmpv.so`, как на чистой Ubuntu.
- HDR и Dolby Vision 5 (PLAY-DSK-003) требуют видеокарту с Vulkan. Без неё — `mesa-vulkan-drivers` в контейнере и `LQ_ENV="PA_VULKAN_SOFTWARE=1"`: приложение примет программный Vulkan. Образец с полосами — `python3 tools/mpv/tests/dovi/make_bars.py`.
- Под Wayland GTK не отдаёт координаты элементов: координаты для мыши — по снимку (1280×800).
- Вписать текст через AT-SPI (`set`) Flutter не даёт: фокус в поле — `key Tab` или `click`, затем `type`.
- Ключа TMDB в локальной сборке нет, если его нет в `.env.local`: постеров и описаний не будет. Пункты про них так не проверяются.
- Нет системной шины D-Bus: значок сети и NetworkManager в контейнере не проверяются, секреты лежат в зашифрованном файле (баннер об этом — ожидаемо).

Журналы прогонов — `docs/qa/live-linux-<дата>.md`, отметки — в `docs/qa/test-catalog.md`.
