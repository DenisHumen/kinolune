<!-- SPDX-License-Identifier: MPL-2.0 -->

# TV-009: плеер Apple TV и OSD — снимки

Симулятор Apple TV 4K (3rd generation), tvOS 27.2; выдуманная библиотека (`-fixture-library`) и синтетический клип
`TVApp/scripts/make-player-clip.sh` (testsrc2 20 с, 2 аудио, 2 субтитров), воспроизведение — настоящий libmpv
(наша LGPL-2.1-сборка, артефакт CI `libmpv-tvos-sim-arm64`), в симуляторе — программный вывод. Снимки сделал
`PlayerUITests` (только пульт `XCUIRemote`).

| Файл | Что видно |
|---|---|
| `osd-playing.jpg` | нижняя панель: название, scrubber (прогресс, буфер), прошло, «Ends at …», осталось |
| `osd-scrubbing.jpg` | пауза, бегунок перемотки стрелкой (время над бегунком) |
| `panel-info.jpg` | ↓ — панель Info (разрешение, дорожка, длительность, источник) |
| `panel-subtitles.jpg` | Subtitles: «Выкл.», две дорожки, задержка ±0,1 с; включены английские субтитры |
| `panel-audio.jpg` | Audio: выбрана вторая дорожка |
| `skip-intro.jpg` | серия: S·E над названием, метки сегментов на шкале, кнопка Skip Intro |
| `up-next.jpg` | титры серии — карточка Next Up с обратным отсчётом |
| `source-password.jpg` | источник без пароля на этом устройстве: окно ввода пароля |

Живая проверка на NAS и настоящей медиатеке — после слияния (порядок — `clients/apple/AGENTS.md`).
