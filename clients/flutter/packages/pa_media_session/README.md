<!-- SPDX-License-Identifier: MPL-2.0 -->
# pa_media_session — что играет, видно системе (PLAY-DSK-006)

`SystemMediaSession` из `pa_player` сообщает состояние и получает команды; этот пакет показывает их системе:

- **iPhone, iPad, Mac** (`darwin/`): экран блокировки, Пункт управления, «Исполняется» в строке меню, медиаклавиши, наушники, часы — `MPNowPlayingInfoCenter` и `MPRemoteCommandCenter`. На iPhone звонок ставит на паузу и после него продолжает, выдернутые наушники ставят на паузу.
- **Linux** (`lib/src/mpris.dart`): MPRIS 2 — виджет GNOME и KDE, экран блокировки, медиаклавиши, `playerctl`. На шине приложение есть только пока что-то играет или стоит на паузе.
- **Android и Windows** — в другом месте: `PaPlayerPlugin` и раннер Windows, тот же канал `app.kinolune/media_session`.

Там же, в `darwin/`, — вывод звука своего движка музыки (MUS-011): `PulledAudioOutput` забирает кадры у `pa-audio` через `AVAudioSourceNode`, канал `app.kinolune/audio_output`. На звонки и наушники он сам не реагирует — это делает медиасессия.

Тесты: `flutter test` поднимает свою шину D-Bus внутри процесса; `swift test` в `darwin/` проверяет звуковой граф без Flutter и без устройства.
