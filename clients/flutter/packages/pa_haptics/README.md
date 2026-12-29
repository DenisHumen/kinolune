<!-- SPDX-License-Identifier: MPL-2.0 -->
# pa_haptics — тактильная отдача (UI-062)

Один сервис на всё приложение: виджеты сообщают, **что произошло** (`Haptics.play(HapticEvent.toggleOn)`), а пакет решает, играть ли и как. Прямые вызовы `HapticFeedback` в приложении и плеере не используются.

- **Где играет:** только на телефонах (`Haptics.instance.supported` выставляет приложение по форм-фактору). Компьютеры и ТВ — ничего, бэкенд там пустой.
- **Настройки:** «Тактильная отдача» (`enabled`, по умолчанию вкл.) и «Сила отдачи» (`intensity`: слабая, средняя, сильная).
- **Системные выключатели:** Android — «Виброотклик при касании» (`Settings.System.HAPTIC_FEEDBACK_ENABLED`; на API 33+ ещё и `VibrationAttributes.USAGE_TOUCH`, которую система глушит и масштабирует сама); iOS — «Системная тактильная отдача» действует на `UIFeedbackGenerator`.
- **«Уменьшить движение»:** декоративные события (`HapticEvent.decorative`: карточка, смена раздела, свайп, тики пикера и перемотки) не играют, подтверждения действий остаются.
- **Частота:** повтор того же события быстрее `minGap` (35 мс для тиков, 70 мс для остальных) отбрасывается.
- **Тесты:** `FakeHapticsBackend` записывает события; `Haptics.debugReplace(Haptics(backend: fake)..supported = true)`.

## Рисунки

| Событие | Android (API 30+, примитивы) | iPhone |
|---|---|---|
| `tap` — кнопка | CLICK 0.5 | Impact light |
| `cardTap` — карточка | TICK 0.6 | Impact soft |
| `toggleOn` / `toggleOff` | CLICK 0.8 / TICK 0.7 | Impact rigid / soft |
| `selection`, `pickerTick`, `scrubTick` | TICK 0.45, LOW_TICK 0.8, LOW_TICK 0.6 | Selection |
| `pageChange` — раздел | QUICK_FALL 0.35 | Core Haptics: мягкий тупой транзиент |
| `swipe` | QUICK_FALL 0.5 → TICK | Core Haptics: затухающий continuous + щелчок |
| `longPress` | THUD 0.7 | Core Haptics: нарастание + глубокий удар |
| `refresh` | QUICK_RISE → CLICK | Core Haptics: натяжение + резкий отпуск |
| `success` / `warning` / `error` | 2 растущих CLICK / сильный+слабый / 3 падающих удара | Notification success / warning / error |
| `scrubChapter` — начало главы | CLICK 0.65 | Core Haptics: резкий транзиент |
| `play` / `pause` | QUICK_RISE → CLICK / CLICK → QUICK_FALL | два транзиента: нарастающих / затухающих |

Запасные пути Android: без LOW_TICK/THUD — те же рисунки на CLICK/TICK; API 29 — `VibrationEffect.EFFECT_*`; API 26–28 с управлением амплитудой — короткие волны; иначе — `HapticFeedbackConstants` окна. Сила: ×0.6 / ×1.0 / ×1.4 (не больше 1.0), у предустановленных эффектов — на ступень легче или тяжелее.

iOS-часть — `ios/pa_haptics` (Swift Package Manager и CocoaPods); на железе пока не проверялась.

## Вибрация в такт звуку (PLAY-023)

Телефон вибрирует вместе с басом и ударами фильма ([ADR](../../../../docs/adr/NNNN-film-haptics-from-mpv-levels.md)). Код — `lib/src/film`:

- `FilmSoundSource` — что даёт движок: уровни окон по 12 мс (`SoundWindow`), место, которое слышно сейчас, и сигнал о скачке. У движка с PCM уровни считает `PcmWindowMeter`; libmpv меряет сам (`pa_player`, `MpvLevelTap`).
- `EnvelopeAnalyzer` — огибающая баса (атака 5 мс, спад 80 мс) и удары, относительно громкости последних секунд.
- `HapticScheduler` — отдаёт события не раньше чем за 100 мс до звука; пауза, перемотка и скорость отзывают отправленное.
- `FilmHapticsGate`, `HoldDetector` — когда молчать: наушники, AirPlay, Cast, внешний экран, фон, PiP, энергосбережение, заряд ниже 20 %, телефон не в руках.
- `FilmHaptics` — настройки (`enabled`, `strength`, `loudOnly`); `FilmHapticsSession` — один плеер.
- `FilmHapticsBackend` — канал `app.kinolune/haptics_film`; есть на iPhone и на Android. В тестах — `FakeFilmHapticsBackend`.

**Android** (`FilmHaptics*.kt`). Кривой, которую можно продолжать на ходу, у Android нет: новый эффект заменяет прежний. Поэтому `FilmHapticsWave` рисует волну `createWaveform` от этого мгновения до конца известного и отдаёт её примерно раз в 60 мс, а при ударе — сразу. Мотор без управления амплитудой играет только удары. Система масштабирует вибрацию своей настройкой «вибрация мультимедиа» (Android 13+). По умолчанию на Android выключено: на телефоне ещё никто не проверял ([список](../../../../docs/checks/android/PLAY-023.md)).

Тесты Kotlin: `android/src/test`. В CI их нет, как и у других пакетов Flutter: запускать из собранного приложения, `gradle :pa_haptics:testDebugUnitTest` в `clients/flutter/app/android`.
