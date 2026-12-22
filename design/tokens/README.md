<!-- SPDX-License-Identifier: MPL-2.0 -->

# tokens/ — дизайн-токены (W3C DTCG)

Источник правды для цвета, типографики, отступов, радиусов, материалов, фокуса и движения всех клиентов Kinolune (DSN-002). Формат — [Design Tokens Format Module 2025.10](https://www.designtokens.org/): `$value`, `$type`, `$description`, ссылки `{group.token}`, цвета — объекты `{colorSpace, components, alpha?, hex}`, размеры — `{value, unit}`.

Визуальное направление — tvOS / HIG: тёмная тема по умолчанию, глубина через фокус-масштаб, тень и материалы, крупные отступы на TV. Значения перенесены из `docs/research/01-product-ux-design.md` §4.2–4.7; отступления от исследования помечены в `$description` конкретного токена.

## Файлы и слои

| Файл | Слой | Что внутри |
|---|---|---|
| `primitive.tokens.json` | primitive | Палитра (gray, white/black-alpha, lune — бренд-акцент Kinolune (DSN-006), red — LIVE, green, amber), отступы 0–100 (база 4 pt), радиусы, размеры, blur, шрифт, веса, длительности, кривые, коэффициенты. **Из кода платформ не используются.** |
| `semantic.tokens.json` | semantic, тёмная тема | `bg/*`, `text/*`, `icon/*`, `border/*`, `accent/default|pressed|subtle|live`, `status/*`, `state/*`, `focus/*` (fill, label, ring, scale.poster/card/button/hover/press, shadow, specular, tilt, parallax, idle-dim), `badge/*`, `scrim/*`, `glass/thin|regular|thick` (tint, opacity, blur, saturation, highlight, sheen, shadow-color, shadow, fallback), `motion/*` |
| `themes/light.tokens.json` | переопределение | Светлая тема (телефон, планшет, десктоп; TV всегда тёмный). Переопределяет **только существующие** semantic-токены |
| `palettes/<имя>.tokens.json` | палитра | Палитра редизайна v2 ([docs/design/palette-v2.md](../../docs/design/palette-v2.md)): **один файл базовых цветов** — `bg.base`, `bg.elevated`, `text.primary`, `text.secondary`, `accent.default`, `text.link` (акцент 2) и при желании `status.*`. Сейчас `onyx` («Оникс», выбор владельца 2026-12-18) — палитра по умолчанию (DSN-036), `bordeaux-graphite` (прежняя № 12, DSN-030) и `graphite-silver` («Графит и серебро») — для сравнения (в приложении — скрытая строка «Палитра (сравнение)» в «Оформлении»). Каждая палитра даёт два варианта: тёмный `<имя>` поверх тёмной темы и светлый `<имя>-light` поверх светлой (базовые цвета сдвигаются в OKLCH: фон L 0,965, поверхность L 0,995, текст L 0,22, акценты и статусы темнеют до 4,6:1). Flutter: `PaColorScheme.<палитра>`/`<палитра>Light`, `PaGlassScheme.…`, `PaPalette.<палитра>`; CSS: `data-palette="<имя>"`; Apple TV читает файл палитры сам (`RedesignPalette`), Android — пока без палитр |
| `palette.derive.json` | формулы палитры | Все роли, которые палитра не задаёт, выводятся **формулой** из базовых (DSN-024, DSN-030), по порядку файла: `{color, alpha}` — роль с прозрачностью; `{mix: [a, b, w]}` — смесь в OKLab (как CSS `color-mix(in oklab)`); `{contrast: [кандидаты], on}` — кандидат с лучшим контрастом (подпись на акценте). Сейчас: поверхности, `bg.sunken`, hover/selected, третичный текст, подпись на акценте, рамки, нажатый и мягкий акцент, фокус, всё стекло. Палитра такие роли задавать не может (ошибка валидатора); контраст проверяется в обоих вариантах |
| `density/{tv,desktop,tablet,phone}.tokens.json` | плотность | `type/*` (display, title1, title2, headline, subtitle, body, callout, caption, caption2, timecode), `layout/*` (поля, safe area TV 60/80, отступы, ширины постеров и карточек, колонки), `shape/*` (радиусы карточек/панелей/кнопок), `icon-size/*`, `control/*`. **Без цветов**; набор токенов во всех профилях одинаковый |
| `component.tokens.json` | component | `poster`, `card`, `button`, `media-badge`, `osd`, `dialog` — привязки к ролям |
| `contrast.pairs.json` | — | Пары «текст/фон» для проверки контраста (не токены). Слой фона — токен, цвет `{color, alpha}`, потолок яркости подложки `{cap}` или плоский блик `{highlight}`; `expect` закрепляет число из решения (ADR-0258) до второго знака; `themes` — только эти темы или палитры |

Ссылки идут только вниз: component → semantic/density → primitive. Код платформ берёт semantic, density и component.

### Типографика (pt; размер/интерлиньяж)

| Токен | TV | Desktop | Tablet / Phone |
|---|---|---|---|
| display | 76/96 semibold | 40/48 bold | 34/41 bold |
| title1 | 57/66 semibold | 28/34 bold | 28/34 bold |
| title2 | 48/56 medium | 22/28 semibold | 22/28 semibold |
| headline | 38/46 medium | 15/20 semibold | 17/22 semibold |
| subtitle | 38/46 regular | 15/20 regular | 17/22 regular |
| body | 29/36 medium | 13/18 regular | 17/22 regular |
| callout | 31/38 medium | 13/18 medium | 16/21 medium |
| caption | 25/32 medium | 11/14 regular | 13/18 regular |
| caption2 | 23/30 medium, tnum | 10/13 medium, tnum | 11/13 medium, tnum |
| timecode | = caption, tnum | = caption, tnum | = caption, tnum |

TV-размеры — по tvOS HIG (минимум 23, тело 29). Табличные цифры — `$extensions["org.project-alpha"].fontFeatures = ["tnum"]`. В DTCG `lineHeight` — множитель, поэтому интерлиньяж записан как отношение.

## Проверки

```bash
just design setup      # один раз: npm ci в design/
just design check      # всё, что проверяет CI
just design contrast   # таблица контраста всех пар
```

`scripts/validate-tokens.mjs` (без зависимостей) проверяет:

1. структуру DTCG: зарезервированные ключи, токен не содержит детей, у каждого токена есть `$type` (свой или группы), значения соответствуют типу (цвет: srgb, компоненты 0–1, `hex` совпадает с компонентами; размеры px/rem; длительности ms/s; составные типы — по полям);
2. ссылки: существуют, совместимы по типу (в том числе внутри shadow/typography/transition/gradient), без циклов — для **каждой** комбинации тема × плотность (2 × 4);
3. правила слоёв: темы только переопределяют, профили плотности одинаковы по набору и без цветов, один путь — в одном слое;
4. контраст WCAG 2.x для всех пар из `contrast.pairs.json` в обеих темах и в каждой палитре: текст ≥ 4.5:1, неактивный текст и нетекстовые элементы (кольцо фокуса, контур бейджа, прогресс) ≥ 3:1. Полупрозрачные фоны (стекло, scrim, подложка бейджа) проверяются поверх худших случаев арта — чёрного и белого.

Число проверок печатает `npm run tokens:validate`, сами значения для каждой темы и палитры — `just design contrast`.

## Экспорт в код (DSN-003)

`scripts/tokens-build.mjs` (без зависимостей, решение — [`../decisions/0003-token-codegen.md`](../decisions/0003-token-codegen.md)) резолвит каждый semantic-, density- и component-токен для всех комбинаций тема × плотность и раскладывает их одинаково на всех платформах: токены, зависящие от темы, — в `PaColorScheme` (`dark`, `light`), от плотности — в `PaDensity` (`tv`, `desktop`, `tablet`, `phone`), остальные — константы `PaTokens`. Primitive-токены не экспортируются. Имя — путь в camelCase: `bg.elevated-2` → `bgElevated2`.

| Платформа | Файл | Типы |
|---|---|---|
| Flutter | `flutter/pa_design/lib/src/tokens.g.dart` | `Color`, `double`, `Duration`, `Cubic`, `BoxShadow`, `LinearGradient`, `TextStyle` (Inter, `opsz`), `PaTransition`. API релиза 0.1 сохранён |
| Apple (SwiftUI) | `tokens/generated/apple/Tokens.swift` | `Color` (sRGB), `CGFloat`, `Double`, `TimeInterval` (с), `PaCurve`, `PaShadow`, `PaGradient`, `PaTransition` (`.animation`), `PaTypography` (`.font` — системный SF, DSN-ADR-0002). Подключается в `clients/apple/TVApp/project.yml` |
| Android (Kotlin) | `tokens/generated/android/PaTokens.kt`, пакет `app.kinolune.design` | без зависимостей: цвет — ARGB `Int` (`Color(Int)` в Compose), размеры — `Float` dp/sp, длительности — `Long` мс, `PaCurve`, `PaShadow`, `PaGradientStop`, `PaTransition`, `PaTypography` |
| Web (CSS) | `tokens/generated/web/tokens.css` | custom properties `--pa-<путь>`; по умолчанию тёмная тема и плотность desktop на `:root`, переключение — `data-theme="light"`, `data-density="tv|tablet|phone"`, палитра — `data-palette="<имя>"` на любом элементе. Типографика — шорткат для `font` плюс `-letter-spacing` и `-font-feature-settings` |

```bash
just design tokens     # проверить JSON и перегенерировать код всех платформ
just design check      # то же, что CI
```

**CI-гейт** (workflow `Design`, `npm run check`): `tokens:check` падает, если JSON изменили без перегенерации (любой из четырёх файлов отличается от сгенерированного), `tokens:validate` — если пара из `contrast.pairs.json` ниже своего минимума. Минимум ниже 4.5:1 разрешён только с полем `note` (крупный или неактивный текст, нетекстовый элемент) и не ниже 3:1. Сгенерированное руками не правится.

## Жидкое стекло (DSN-024)

Материал панелей поверх контента (palette-v2, «Требование 2»). Уровни `glass.thin` (OSD, чипы), `glass.regular` (панели, меню), `glass.thick` (модальные окна); у каждого:

| Токен | Что |
|---|---|
| `tint` | тонкая вуаль поверх размытого фона; в палитре — цвет страницы (`bg.base`) @ `opacity`, без тёплого оттенка поверхности (DSN-034) |
| `opacity` | прозрачность вуали в палитрах (38 / 46 / 54 %) |
| `blur`, `saturation` | радиус размытия фона и усиление насыщенности после размытия (×1,6 / 1,7 / 1,8 — цвета под стеклом не сереют) |
| `highlight` | кромка 1 px: ярче всего сверху, по бокам — четверть, снизу — половина (рисует `PaGlass`) |
| `sheen` | блик вдоль верхнего края, гаснет к ~45 % высоты |
| `shadow-color`, `shadow` | мягкая тень снаружи панели (внутри не рисуется, чтобы не мутить стекло) |
| `fallback` | цвет без размытия: слабое устройство, «Уменьшить прозрачность», высокий контраст |

Цвета стекла в палитрах **выводятся генератором** из `palette.derive.json` (формула: ссылка на роль палитры × прозрачность — число или ссылка на числовой токен), поэтому палитра остаётся файлом базовых цветов: смена `bg.base`, `bg.elevated` или `text.primary` в одном файле палитры меняет всё стекло (тест `glass is derived from each palette` на двух палитрах). Контраст текста на `fallback` проверяется и для выведенных значений. Тёмная и светлая темы по умолчанию пока держат свои значения стекла (вид релиза не меняется); переход на палитру по умолчанию — DSN-017.

Во Flutter стекло рисует `PaGlass` из `pa_design` (`BackdropFilter`: размытие, затем насыщенность — `PaGlass.backdropFilterOf`, его же берут чипы `FrostedSurface`; вуаль + блик + кромка + тень), значения берёт из сгенерированного `PaGlassScheme` (`dark`, `light` и по одному на палитру). Над экранами ставится `PaGlassSettings` (схема/палитра, профиль производительности, «Уменьшить прозрачность»); при `PaPerformanceProfile.reduced`, `reduceTransparency` или системном высоком контрасте стекло рисуется цветом `fallback` без `BackdropFilter`. На Apple за тем же API позже встанет нативный материал. Экраны на `PaGlass` пока не переведены (DSN-020).

## Движение (DSN-025)

Задел редизайна: все длительности, кривые и пружины UI — токены `motion/*` (`semantic.tokens.json`), код их не задаёт.

| Токен | Значение | Что |
|---|---|---|
| `motion.duration.instant / fast / normal / slow` | 100 / 200 / 300 / 500 мс | шкала длительностей |
| `motion.curve.standard / emphasized / decelerate / accelerate` | кривые Безье | обычное движение, акцентный вход, вход и остановка, уход |
| `motion.focus.response`, `damping`, `out-duration` | 0,3 с, 0,8, 0,2 с | пружина фокуса и наведения, уход фокуса быстрее |
| `motion.preview.delay`, `in`, `out` | 3 с, 0,3 с, 0,2 с | окошко-превью при наведении (palette-v2) |
| `motion.dim.transition`, `saturation`, `brightness` | 0,5 с ease-in, 0,6, 0,8 | посерение соседних карточек и его предел |
| `motion.count.roll` | 0,75 с | «катящееся» число зрителей (TWI-044) |
| `motion.press / page / osd / hero / crossfade-art / crossfade-debounce` | | переходы из исследования 01 §4.7 |

Во Flutter все `motion.*` собраны ещё и в один набор `PaMotionTokens.standard` (генератор, `emitMotion`); читать их надо через `PaMotion.of(context)` из `pa_design` — он учитывает «Уменьшить движение» ОС и настройку приложения (`PaMotionSettings.reduceMotion`): длительности 0, без масштаба, параллакса и наклона; задержка окошка-превью — не движение и остаётся. Набор можно подменить (`PaMotionSettings(tokens: …)`, `copyWith`), не меняя код. Примитивы: `PaAnimatedSwap` (кроссфейд арта с debounce), `PaSpringScale` (масштаб фокуса на пружине), `PaHero` с общим `PaHeroTag.poster(id)` («постер → страница»). На Apple, Android и в вебе токены доступны как обычные константы (`motionPreviewDelay`, `--pa-motion-preview-delay`).

## Открытые вопросы

- Акцент `color.lune.*` («лунный бирюзовый», DSN-006) — цвет бренда Kinolune, см. [`../brand/README.md`](../brand/README.md). Замена рампы перекрашивает всё; контраст проверит CI.
- Коэффициенты фокуса, тени и idle-dim — наше предложение (Apple их не публикует), подбираются на реальном TV.
