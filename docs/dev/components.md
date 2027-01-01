<!-- SPDX-License-Identifier: MPL-2.0 -->

# Компоненты приложения

Какие детали уже есть, как они выглядят в каждом состоянии, какого они размера на телефоне, компьютере и ТВ и какую брать. Задача DSN-010.

- Документ написан по коду, а не по замыслу. Замысел — в [design-system-v3.md](../design/design-system-v3.md) («Стекло и свет») и [tv-mode.md](../design/tv-mode.md).
- **Прежде чем рисовать своё — найдите деталь здесь.** Новая деталь в `app/lib/widgets/` или `pa_design` — новая строка в том же PR.
- Имена в первых колонках таблиц проверяет тест `clients/flutter/app/test/components_doc_test.dart`: он падает, если названного класса или функции нет в названном файле, а также если числа из «Размеры» разошлись с `KDensity`.

Пути сокращены: `app/` — `clients/flutter/app/lib/`, `player/` — `clients/flutter/packages/pa_player/lib/src/`, `design/` — `design/flutter/pa_design/lib/src/`.

## 1. Размеры

Размеры берутся из `KDensity.of(context)`, числа в экранах не пишут. Холст ТВ — 960×540 точек: токены заданы для 1920×1080 и делятся пополам. Планшет живёт по раскладке телефона (`isPhone`); телефон в руке отличает `isCompact` (короткая сторона меньше 600).

<!-- sizes -->

| Что | Телефон и планшет | Компьютер | ТВ |
|---|---|---|---|
| `posterWidth` — ширина постера 2:3 | 112 | 160 | 130 |
| `landscapeWidth` — ширина карточки 16:9 | 280 | 320 | 205 |
| `albumWidth` — ширина обложки 1:1 | 105 | 168 | 137 |
| `gap` — между карточками | 12 | 24 | 20 |
| `rowGap` — между полками | 24 | 32 | 32 |
| `pageInsets.left` — поле страницы | 16 | 32 | 40 |
| `cardRadius` — скругление карточки | 12 | 12 | 8 |
| `panelRadius` — скругление панели | 24 | 24 | 16 |
| `focusScalePoster` — рост постера | 1 | 1.1 | 1.1 |
| `focusScaleCard` — рост карточки | 1 | 1.08 | 1.08 |
| `focusScaleButton` — рост кнопки | 1 | 1.05 | 1.05 |
| `type.display` — самое крупное имя | 34 | 40 | 38 |
| `type.body` — текст | 17 | 13 | 14.5 |
| `type.caption` — подпись | 13 | 12 | 12.5 |

<!-- /sizes -->

Под карточкой — `cardCaptionHeight` (`app/widgets/cards.dart`): место под имя и ещё одну строку, оно растёт вместе с системным размером текста. Палец всегда получает не меньше 48×48, даже если нарисовано меньше (`MinTapTarget`).

## 2. Состояния: общее правило

Почти всё, что нажимается, стоит на `KFocusable` и получает состояния от него. Отдельная деталь описывает только то, чем отличается.

| Компонент | Где в коде | Что делает |
|---|---|---|
| `KFocusable` | `app/widgets/focusable.dart` | Фокус, указатель, палец, клавиши, долгое нажатие и слова для программ чтения |
| `PaSpectralDecoration` | `design/spectral.dart` | Линия света вокруг вещи в фокусе |
| `KFocusLook` | `app/widgets/focusable.dart` | Показывать ли фокус: на компьютере — только после клавиши |

| Состояние | Телефон и планшет | Компьютер | ТВ |
|---|---|---|---|
| Покой | как нарисовано | как нарисовано | как нарисовано; пока фокус на карточке, остальные карточки уходят в тень на 34 % |
| Указатель | нет (мышь у планшета — как на компьютере) | карточка поднимается полностью, на её крае свет за указателем; остальное — на половину роста фокуса | нет |
| Фокус | линия света только после клавиши внешней клавиатуры | линия света с зазором, рост из «Размеров», тень | то же, линия толще в 1,25 раза; свет по карточке плывёт и через 8 с без нажатий останавливается |
| Нажатие | сжатие до 0,97 и отклик в руке | отдельного вида нет | отдельного вида нет; долгий OK открывает меню |
| Выключено | гаснет сама деталь (см. ниже), программа чтения говорит «недоступно» | так же | так же; где сказано — пульт проходит мимо |
| Выбрано | линза: более светлое место и тонкая линия | так же | так же; белое — только фокус |

«Уменьшить движение» (`PaMotion.of(context).reduceMotion`): роста и плывущего света нет, линия света остаётся. Длительность брать через `motion.duration(...)` — она сама станет нулём.

## 3. Кнопки

| Компонент | Где в коде | Размер: телефон / компьютер / ТВ | Когда брать |
|---|---|---|---|
| `KButton` | `app/widgets/focusable.dart` | главная (`lens`) и стоящая рядом (`tall`) — 56 / 54 / 46 в высоту; обычная — по тексту, поля 11 / 11 / 10 | Действие со словом. На странице одна `lens: true`, остальные — обычные |
| `FormAction` | `app/widgets/form_window.dart` | как главная `KButton`; на листе телефона — во всю ширину | Главное действие окна или листа с полями |
| `DetailRoundButton` | `app/screens/detail_actions.dart` | круг 44 / 44 / 42 | Круглое действие на странице фильма, альбома, канала |
| `DetailMoreButton` | `app/screens/detail_actions.dart` | как `DetailRoundButton` | «•••»: всё редкое уходит в его меню |
| `DetailActionRow` | `app/screens/detail_actions.dart` | на телефоне главная во всю ширину, под ней ряд круглых | Ряд кнопок страницы целиком |
| `GlassGroup` | `app/screens/detail_actions.dart` | по кнопкам | Одно стекло под несколькими круглыми кнопками |
| `RowButton` | `app/widgets/thing_row.dart` | круг 44 / 40 / 40 | Тихое действие в конце строки или в заголовке рабочей страницы |
| `OfflineRoundButton` | `app/screens/detail_actions.dart` | как `DetailRoundButton` | «Скачать»: знак и кольцо следуют за загрузкой |
| `FocusIconButton` | `player/ui/focus_button.dart` | `size`, по умолчанию 48 | Кнопка плеера |
| `PromptButton` | `player/video/player_prompts.dart` | по тексту | Капсула поверх видео: «Пропустить», «Дальше», «Повторить» |

| Кнопка | Покой | Указатель | Фокус | Выключена | Занята |
|---|---|---|---|---|---|
| `KButton`, главная | белая капсула с тёмной линзой; на ТВ — полупрозрачная, белое там только фокус | растёт на 2,5 % | белая, линия света | заливка 8 %, слова 40 % | `busy`: кольцо линзы бежит; `progress` — доля фильма |
| `KButton`, обычная | капсула 12 % белого; `primary` — белая (не на ТВ); `destructive` — красные слова | белая капсула, тёмные слова | то же и линия света | заливка вдвое слабее, слова 40 % | нет: берите главную |
| `FormAction` | как главная | как главная | как главная | вся гаснет до 40 % | кольцо бежит, второе нажатие не проходит |
| `DetailRoundButton` | круг 12 % белого, на общем стекле — прозрачный | белый круг | белый круг; на ТВ круг раскрывается в капсулу со словом | `onPressed: null` — не нажимается, вид прежний | `busy` — кольцо без доли, `progress` — с долей |
| `RowButton` | прозрачная; `filled` — 9 % | 16 % | на ТВ белая, на компьютере 16 % и линия | знак 35 %, фокус проходит мимо | нет: кольцо — на картинке строки |
| `FocusIconButton` | прозрачная; `active` — светлое место 20 %; `ring` — чёрная линза | 16 % | белый круг, рост 1,12 | серый знак, фокус проходит мимо | `progress` — доля на кольце |

## 4. Карточки

| Компонент | Где в коде | Картинка | Когда брать |
|---|---|---|---|
| `PosterCard` | `app/widgets/cards.dart` | 2:3, `posterWidth` | Фильм или сериал на полке и в сетке |
| `LandscapeCard` | `app/widgets/cards.dart` | 16:9, `landscapeWidth` | «Продолжить», «Дальше», серия в поиске, своё видео |
| `AlbumCard` | `app/widgets/cards.dart` | 1:1, `albumWidth` | Альбом, плейлист, подборка |
| `ArtistCard` | `app/screens/music/music_widgets.dart` | круг, `albumWidth` | Артист |
| `BookCard` | `app/screens/audiobooks/audiobooks_screen.dart` | 1:1, `albumWidth` | Аудиокнига |
| `SeasonCard` | `app/screens/search_seasons.dart` | 2:3 | Найденный сезон |
| `UpcomingEpisodeCard` | `app/library/show_airing.dart` | 16:9 без кадра, дата | Серия, которая ещё не вышла; не открывается |
| `ProgressStill` | `app/widgets/cards.dart` | кадр с полосой | Кадр начатой вещи внутри карточки |
| `TvFilmCard` | `app/tv_mode/home/tv_first_row.dart` | 16:9 и 2:3 в одном ряду | Только первый ряд главной на ТВ |
| `TwitchLiveCard` | `app/screens/twitch/twitch_widgets.dart` | 16:9 | Эфир: кадр, `LiveMark`, зрители, категория |
| `TwitchVodCard` | `app/screens/twitch/twitch_widgets.dart` | 16:9 | Запись эфира |
| `TwitchClipCard` | `app/screens/twitch/twitch_widgets.dart` | 16:9 | Клип |
| `TwitchCategoryCard` | `app/screens/twitch/twitch_browse.dart` | 3:4 | Категория |
| `DeviceTile` | `app/widgets/device_tile.dart` | предмет, а не значок | Телефон, ТВ, сервер; `dim` — не в сети (50 %) |

Состояния карточек, кроме общих:

- **Просмотрено** — картинка приглушена (`WatchedDim`, `app/widgets/watched_dim.dart`), под указателем и в фокусе яркая; знак — `WatchMark`.
- **Начато** — полоса `KProgressBar` у нижнего края; сколько осталось, сказано один раз под карточкой.
- **Сервер или диск не в сети** — картинка без цвета (`ReachArt`, `app/widgets/reach_art.dart`).
- **Картинки нет** — рисунок по имени (`Artwork`, `app/widgets/artwork.dart`), а не пустое место.
- **Загрузка** — `WaitingCard`.
- **Меню** — долгое нажатие, правая кнопка, долгий OK. **Быстрый просмотр** — пробел на компьютере.

## 5. Ряды, сетки, заголовки

| Компонент | Где в коде | Размер | Когда брать |
|---|---|---|---|
| `MediaRow` | `app/widgets/cards.dart` | высота — картинка, подпись и воздух 6 / 6 / 12 | Любая полка. «Все» — в заголовке, на ТВ — плиткой в конце |
| `CardGridDelegate` | `app/widgets/cards.dart` | столбцов — сколько войдёт | Любая сетка карточек |
| `EpisodeRow` | `app/screens/episode_row.dart` | карточка до 300 / 300 / 205 | Серии сезона в строку |
| `AlphabetScrubber` | `app/widgets/alphabet_scrubber.dart` | полоса 24 | Указатель букв у стены по имени; на ТВ его нет |
| `PageTitle` | `app/widgets/cards.dart` | `headlineLarge` | Имя раздела с действиями в конце |
| `DetailSection` | `app/screens/detail_sections.dart` | отступ сверху 32 / 32 / 28 | Раздел страницы фильма: актёры, дополнения |
| `TitleBanner` | `app/screens/title_banner.dart` | не ниже заданного | Картинка с именем и кнопками наверху страницы |
| `DetailHero` | `app/screens/detail_sections.dart` | 0,64 (телефон в руке), 0,7 (планшет), 0,84, 0,9 экрана | Первый экран фильма и сериала |
| `CoverHero` | `app/screens/music/music_widgets.dart` | обложка 140 / 232 / 190 | «Послушать дальше» наверху музыки и книг |
| `CoverPageHeader` | `app/screens/music/music_widgets.dart` | в руке — столбиком | Альбом, артист, плейлист, книга |
| `StreamHero` | `app/screens/twitch/stream_parts.dart` | во всю ширину | Кадр эфира наверху «Стримов» и канала |
| `CreditsRow` | `app/screens/detail_sections.dart` | лицо 76 / 92 / 96 | Актёры и создатели |

## 6. Чипы, вкладки, бейджи

| Компонент | Где в коде | Покой → выбрано | Когда брать |
|---|---|---|---|
| `FilterPill` | `app/widgets/glass_pill.dart` | матовая → линза 20 % с линией; `onTap: null` — не нажимается | Фильтр: включить и выключить |
| `ChoicePill` | `app/screens/twitch/stream_parts.dart` | на чипе — выбранное | Одно из нескольких; варианты — стеклянным меню |
| `LiquidTabs` | `app/widgets/liquid_tabs.dart` | капля перетекает под выбранную | Разделы одной страницы, сезоны |
| `TabStrip` | `app/screens/twitch/stream_parts.dart` | то же | Вкладок больше, чем места: капсула цела, вкладки едут внутри |
| `GlassNavBar` | `app/shell/glass_nav_bar.dart` | линза под разделом; высота 52 / 46 / 40 | Разделы приложения: компьютер и планшет |
| `TvTopBar` | `app/tv_mode/shell/tv_top_bar.dart` | высота 36 | Разделы в «Режиме ТВ» |
| `TechBadge` | `app/screens/detail_sections.dart` | не нажимается | «4K», «HDR10»: словом, без чужих логотипов |
| `LiveMark` | `app/screens/twitch/stream_parts.dart` | не нажимается | Знак эфира; красный — только он |
| `WatchMark` | `app/widgets/watched_art.dart` | не нажимается | «Просмотрено» и «начато» |
| `PaSourceBadge` | `design/source_badge.dart` | не нажимается | Знак вида источника |

Под указателем и в фокусе чип и вкладка — белые, слова тёмные; ширина не меняется ни в каком состоянии, соседи не сдвигаются.

## 7. Строки и настройки

| Компонент | Где в коде | Высота не меньше | Когда брать |
|---|---|---|---|
| `ThingRow` | `app/widgets/thing_row.dart` | 56 / 48 / 48 | Вещь, у которой есть состояние: источник, папка, файл, загрузка |
| `ThingPicture` | `app/widgets/thing_row.dart` | 48 / 44 / 46 | Картинка строки: `busy` и `progress` — кольцо, `waiting` — очередь, `dim` — ушло, `tone` — ошибка |
| `SettingsTile` | `app/widgets/settings_tiles.dart` | 46 / 46 / 44 (52 с пояснением) | Строка настройки: имя и ответ в конце |
| `SettingsSwitchTile` | `app/widgets/settings_tiles.dart` | как `SettingsTile` | Включить и выключить |
| `SettingsChoiceTile` | `app/widgets/settings_tiles.dart` | как `SettingsTile` | Одно из нескольких, меню растёт из строки |
| `SettingsSliderTile` | `app/widgets/settings_tiles.dart` | как `SettingsTile` и ползунок | Величина |
| `SettingsSection` | `app/widgets/settings_tiles.dart` | по строкам | Строки под одним именем |
| `TrackRow` | `app/screens/music/music_widgets.dart` | по строкам текста | Песня или глава; играющая освещена, у неё три столбика уровня |
| `ChannelTile` | `app/screens/twitch_screen.dart` | по `ThingRow` | Канал в списке |
| `KSwitch` | `app/widgets/k_switch.dart` | 52×32 | Только внутри строки |
| `KSlider` | `app/widgets/k_slider.dart` | 48 | Ползунок: влево и вправо меняют значение, вверх и вниз уходят |

| Деталь | Покой | Указатель | Фокус | Выключено |
|---|---|---|---|---|
| `ThingRow` | прозрачная | 9 % | компьютер — линия внутри строки; ТВ — белая плашка, слова тёмные | вся 42 %, фокус проходит мимо |
| `SettingsTile` | на своей подложке | 9 % | ТВ — белая плашка; компьютер — линия | без `onTap` — просто текст |
| `KSwitch` | выключен — пустой с обводкой, включён — светлая капсула с тёмной линзой | линза 24 → 27, свет на крае | фокус у строки; `onPlaque` меняет тёмное и светлое местами | 38 % |

## 8. Поля, окна, сообщения

| Компонент | Где в коде | Размер | Когда брать |
|---|---|---|---|
| `KField` | `app/widgets/form_window.dart` | по тексту, поля 14 | Поле формы: имя над ним, помощь под ним |
| `SettingsField` | `app/widgets/settings_field.dart` | в строку настроек | Ключ или логин в Настройках: сохраняется при выходе из поля |
| `searchDecoration` | `app/widgets/named_field.dart` | капсула | Любой поиск |
| `showKForm` | `app/widgets/form_window.dart` | до 560, на ТВ 620; на телефоне — лист снизу | Окно с полями или выбором |
| `FormWindow` | `app/widgets/form_window.dart` | то же | Содержание такого окна, шаги `place` |
| `KWindow` | `app/widgets/k_window.dart` | до 440; с содержанием на ТВ до 540 | Вопрос с одним-тремя ответами; на ТВ фокус на безопасном |
| `showKSheet` | `app/widgets/k_overlays.dart` | 520, на ТВ 620 | Лист на телефоне, окно на остальном |
| `showLongPressMenu` | `app/widgets/long_press_menu.dart` | по словам | Любое меню |
| `KMessage` | `app/widgets/k_message.dart` | до 520, на ТВ 572; не ниже 48, на ТВ 56 | Короткий ответ приложения; одевает любой `SnackBar` сам |
| `NoticeCapsule` | `app/widgets/notice_capsule.dart` | по ширине места | Приложение говорит само: новинки, эфир, обновление |
| `NoticeCard` | `app/widgets/notice_card.dart` | по ширине полки | Один раз сказать, что уходит с устройства |
| `HandoffBanner` | `app/sync/handoff_ui.dart` | по ширине полки | «Продолжить на этом устройстве» |
| `PinPad` | `app/profiles/pin_pad.dart` | PIN 4–8 цифр | Вход в профиль и в «Личное» |
| `ProfilePickerScreen` | `app/profiles/profile_picker.dart` | диск 118 в руке, 140–168 на остальном, 132 на ТВ | Кто смотрит |

Состояния поля `KField`: покой — матовое; фокус — рамка 2 цвета ссылки; ошибка (`error`) — красная рамка 70 % и слова вместо помощи; выключено (`enabled: false`) — имя серое; секрет (`secret`) — точки, «глаз» везде, кроме ТВ. Состояния `PinPad`: неверный PIN — набор вздрагивает и слова объясняют; слишком много попыток — отсчёт `м:сс`, и клавиши не нажимаются, пока он идёт.

## 9. Ждём, пусто, ошибка

Главное правило: **страница, которая читается, показывает свою форму, а не крутилку.** Это `PaWaiting` и фигуры из `app/widgets/waiting.dart`:

- первые 0,2 с ничего не видно — быстрая страница не мигает, но место занято сразу;
- фигуры стоят там и такого размера, где и какого будет содержание: ничего не прыгает;
- медленно дышат четыре раза (10,4 с) и замирают: телевизор, который ждёт сервер всю ночь, ничего не рисует; при «Уменьшить движение» стоят сразу;
- программа чтения один раз говорит `label`. На странице говорит **один** `PaWaiting`; у второго и у части уже читаемой страницы `label` не задают.

| Компонент | Где в коде | Чьё место держит |
|---|---|---|
| `PaWaiting` | `design/waiting.dart` | Оболочка: задержка, дыхание, покой, слова |
| `WaitingShape` | `app/widgets/waiting.dart` | Картинка, кнопка |
| `WaitingLine` | `app/widgets/waiting.dart` | Строка текста этого стиля |
| `WaitingCard` | `app/widgets/waiting.dart` | `PosterCard`, `LandscapeCard`, `AlbumCard` |
| `WaitingRow` | `app/widgets/waiting.dart` | `MediaRow` |
| `WaitingWall` | `app/widgets/waiting.dart` | Сетка: отдайте ей тот же `gridDelegate` |
| `WaitingWords` | `app/widgets/waiting.dart` | Имя, факты и кнопка на картинке |
| `WaitingSliver` | `app/widgets/waiting.dart` | Остаток экрана под тем, что уже видно |
| `WaitingPage` | `app/widgets/waiting.dart` | Страница целиком |
| `WaitingRows` | `app/widgets/waiting.dart` | Ответ поиска |
| `WaitingFields` | `app/widgets/waiting.dart` | Форма с `KField` |
| `WaitingQr` | `app/widgets/waiting.dart` | Код входа и его QR-код |
| `WorkWaiting` | `app/widgets/work_page.dart` | `ThingRow`: источники, папки, файлы |
| `SettingsWaiting` | `app/widgets/settings_tiles.dart` | `SettingsTile` |
| `CreditsWaiting` | `app/screens/detail_sections.dart` | `CreditsRow` |
| `CoverShelfShape` | `app/screens/music/music_widgets.dart` | Раздел «Музыка» |
| `StreamShapes` | `app/screens/twitch/stream_parts.dart` | Полки «Стримов» |
| `RowShapes` | `app/screens/twitch/stream_parts.dart` | Каналы, загрузки, история чата |
| `ChatShapes` | `app/screens/twitch/stream_parts.dart` | Чат |
| `KWaiting` | `app/widgets/k_waiting.dart` | Кольцо: только рядом со словами или на месте знака, где формы нет |

| Компонент | Где в коде | Когда брать |
|---|---|---|
| `EmptyState` | `app/widgets/cards.dart` | Пустой раздел или поиск: рисунок, фраза, одно действие. На ТВ — без рисунка |
| `MoonPage` | `app/widgets/moon.dart` | Приложение ждёт человека: первая пустая главная |
| `WorkEmpty` | `app/widgets/work_page.dart` | Пустая рабочая страница |
| `WorkFailed` | `app/widgets/work_page.dart` | Рабочую страницу не удалось прочитать: почему и «Повторить» |
| `FriendlyErrorView` | `app/errors/error_view.dart` | Ошибка простыми словами и одно действие |
| `CalmErrorText` | `app/widgets/calm_error.dart` | Ошибка строкой среди другого |
| `FormTrouble` | `app/widgets/form_window.dart` | Ошибка в форме: сама приходит в видимую часть |
| `ServerOffNotice` | `app/widgets/reach_art.dart` | Часть фильмов не в сети |

## 10. Плеер и то, что играет

| Компонент | Где в коде | Размер | Когда брать |
|---|---|---|---|
| `Scrubber` | `player/ui/scrubber.dart` | линия 6, `inline` — в панели | Место в фильме: превью и имя главы под указателем |
| `SkipPrompt` | `player/video/player_prompts.dart` | капсула | «Пропустить заставку»; светлое место заполняет её до прыжка |
| `NextPrompt` | `player/video/player_prompts.dart` | карточка | Следующая серия с обратным отсчётом на кольце |
| `PlayerMessage` | `player/video/player_prompts.dart` | посередине | Почему не играет и что сделать |
| `StatsOverlay` | `player/video/osd_overlays.dart` | угол | Цифры о воспроизведении; нажатий не берёт |
| `MiniPlayer` | `player/music/mini_player.dart` | 64 / 72 / 64 | Одна капсула для музыки и книг |
| `PlayingStage` | `player/music/playing_stage.dart` | весь экран | Страница того, что играет |
| `NowPlayingQueue` | `player/music/queue_panel.dart` | панель рядом | Очередь |
| `LyricsView` | `player/music/lyrics_view.dart` | панель рядом | Текст песни |
| `ElsewhereBar` | `app/widgets/elsewhere_bar.dart` | как мини-плеер | Фильм играет на другом устройстве |
| `TwitchChatPanel` | `app/features/twitch/chat/chat_panel.dart` | столбик | Чат эфира и записи |

## 11. Чего в таблицах нет

- Детали одной страницы (имена с `_`) сюда не входят: их не берут в других местах.
- Отдельных размеров для планшета нет: он берёт размеры телефона, и это решение кода (`KDensity`), а не пропуск.
- Снимков состояний здесь нет. Эталоны карточки в каждом состоянии — `design/flutter/pa_design/test/goldens/card_*.png`.
