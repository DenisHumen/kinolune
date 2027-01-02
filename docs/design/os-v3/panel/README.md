<!-- SPDX-License-Identifier: MPL-2.0 -->
# Bottom panel of Kinolune OS Desktop: final design

Base: concept A (one whole panel). From B: the ring as play button and progress, graphite plates with solid silver signs, the order in which things leave a narrow screen, the question before TV mode. From C: the solid panel under a maximised window, the slot that is never empty, the home server row, library links in the launcher.

Pictures of the real Plasma: `docs/screenshots/progress/dsn-078/final-*.png`; they took the place of the concept pictures they were laid against (part 24). From the mockup here: `panel.css` (every size), `panel.js` (parts, icon finishes `FIN`, `fit()`, `place()`), `icons.js`.
Sizes are logical px at 100 %. The Plasma scale does the rest: 150 % for a 1080p television, 300 % for a 4K one.
**Drawn as HTML in Chrome.** What is marked (T) was an assumption about Plasma; what came of it is in part 19, tried in Plasma 6.8.4.

## 1. Order
`[menu][film slot]  ...  [programs]  ...  [state][clock][TV mode]`
Left corner = programs, right corner = cinema. Programs stand in the middle of the screen; if a side zone is in the way they move just enough to keep 16 px.

## 2. Plate
| | Floating | Under a maximised window |
|---|---|---|
| height / margin / radius | 56 / 8 / 20 | 64 / 0 / 0 |
| padding | 4 | 4 top, 12 sides, 12 bottom: no icon moves |
| fill dark / light | `#141416` / `#FDFDFF` at **82 %**, blur 30 px (KWin strength 10) | the same colour, **solid**, no blur |
| edge | 1 px inside: text 26 % top, 12 % from 40 % of the height, 7 % bottom. Light: `#FFFFFF`, 12 %, 18 %, and 1 px outside 10 % | one line on top, 12 % |
| shadow | `0 12 32` black 45 %; light `#040406` 16 % | none |

Without blur or 3D: 94 %, same geometry; popups 100 %. "Less transparency": solid. "More contrast": solid, edge 2 px. Cells 48 high, radius 16 (20 minus 4), gap 4. Pictures inside a cell: inset 6, radius 10.
Both lower corners and the lowest row of pixels press the cell above them: true for the pointer, not for a finger (part 19).

## 3. Colours and type
| Role | Token | Dark | Light |
|---|---|---|---|
| text, signs | `text.primary` | `#F4F4F5` | `#1A1A1B` |
| second line | `text.link` / light glass second label | `#C7C7CC` | `#3A3A40` |
| filled control, mark in use, ring, badge | `focus.fill`, ink `focus.label` | `#F4F4F5` on it `#08080A` | `#1A1A1B` on it `#F3F3F7` |
| well at rest / pointer / in use / open / pressed | text 8 / 10 / 14 (light 11) / 16 / 20 % | | |
| marks of other windows | text 64 % | | |
| track of the ring | text 26 % | | |

No colour anywhere; the spectral ring stays in the app. On an open or pressed cell the second line takes the first colour.
Contrast, computed, worst case (82 % over pure white / black): text 9.7 / 11.2; second line 6.3 / 7.3, on a well 5.0 / 6.3; text on an open cell 6.1 / 8.3; marks 5.0 / 4.4. The track (2.1 / 1.7) carries no meaning alone: the minutes are written beside it.

Inter Variable, tabular figures: titles 13/18 w600, second line 12/16 w400, popup headings 15/20 w600, clock 26/32 w600 tracking -0.02 em, badge 11 w600.

## 4. Icons
- **Kinolune**: black plate, solid crescent (`design/brand/v3/icon-24.svg`) up to 48 px, inner line 22 %. Only this program has the crescent.
- **System programs, dark**: app outline, plate `#5A5A62` to `#2C2C31`, edge white 42 / 14 / 10 %, filled sign `#FFFFFF` to `#C2C2CB`, holes `#34343A`. **Light**: plate `#FFFFFF` to `#D3D3DA`, edge `#1A1A1B` 14 / 17 / 30 %, sign `#45454B` to `#19191C`, holes `#EDEDF1`. Sign = 82 % of the plate; second tone 55 to 62 %. Sign on plate is at least 6.8:1.
- **Programs of other people**: their own icon, no plate, same 34 px box.
- Icon box 34 in the panel (`roundToIconSize: false`, otherwise Kirigami draws 32), 48 in the menu, 32 in notices, 24 in rows.
- Signs of state: one set, `design/icons`, grid 24; stroke on screen 1.5 at 16, 1.6 at 20, 1.75 at 24. New ones: launcher, wired, brightness, bluetooth, night, dnd, sleep, power, speed.
- **The twin icon.** `org.kinolune.welcome.desktop` and its autostart copy say `Icon=app.kinolune`. They get `org.kinolune.welcome` (list with a tick) and their own `StartupWMClass`. Server setup already has its own. Test: no two desktop files of the image have the same `Icon`.

## 5. Menu button
48x48, sign 24: three cells and a filled play triangle.

## 6. Film slot
Well 48, radius 16, padding 6, gap 10. Picture 64x36 (16:9) or 36x36 (music). Text 132 wide, one line each, ellipsis, whole text in the tooltip. Ring 36, line 2.5, sign 18: **the ring is both the button and the progress**, as in the player of the app; there is no second progress line on the picture.

| State | Width | Content |
|---|---|---|
| film plays / paused | 340 | picture, title, "9 min left", back 10, ring, forward 10 |
| music | 312 | cover, track, artist, previous, ring, next |
| nothing plays, something unfinished | 264 | picture, title, minutes left, ring with play |
| all watched | 226 | library sign in a 36 well, "Library" |
| library empty (new computer) | 226 | plus sign, "Add films" |
| switched off in settings, or a children's profile | absent | |

- Ring: play or pause. Rest of the slot: player popup; when nothing plays, opens that film in Kinolune. Wheel: volume of that program. Middle: pause.
- Source: the MPRIS program that started last; five minutes after a pause back to "unfinished".
- Redraw once a minute, only while playing and visible. Seconds only in the open popup. No equaliser, no moving text.
- Settings: "Show unfinished films", "Show what is playing". Private titles must be left out of `continue.json` **and** of MPRIS.

Popup 400 wide, padding 16: picture 16:9 radius 12; title 15, chapter and end time; full screen 36; chapters line 4 px with a 14 px handle (press area 44); previous, back 10, ring 52, forward 10, next.

## 7. Programs
Cell 48, step 52. Icon 34: top 4, left 7. Marks 4 high, 3 from the cell edge, radius 2, gap 3. **One mark is one window**, up to three; 8 wide, the one in use 18 wide and silver.

| State | Look |
|---|---|
| pinned | icon only |
| pointer / pressed | plate 10 / 20 %; pressed: icon x0.94 |
| keyboard | ring 2 px outside the plate |
| starting | icon 50 %, one mark, still; ends with the window or after 10 s |
| open | marks 64 % |
| in use | plate 14 %, long mark |
| copying, downloading | line 34x4 in place of the marks |
| calls | badge 18 high, top right, number, "99+" at most |
| needs an answer | the same badge with "!" |

Press: open, raise, hide; several windows: list. Pointer 400 ms: window pictures 240 wide. Right button or finger 500 ms: menu. Drag: move; a file onto it: open. Middle: new window.
First set: Kinolune, Firefox, Dolphin, Discover, System Settings. Konsole moves to the menu.

## 8. State
One button, padding 14, gap 14, signs 20. Order: microphone / camera / screen in use, layout letters (only with two layouts), number of people watching, sound, network, battery with per cent. Things without cause are absent. Wheel: volume by 5. Middle: mute.

Popup 392 wide, padding 16, about 570 high:
1. Home server: who is watching. Absent if this computer is no server.
2. Sound, brightness: line 36 high, radius 12, handle 4x20, value right; device at the right of the heading. Brightness absent when the screen has no control of it.
3. Network, Bluetooth, night light, do not disturb: 176x56, disc 36 (filled = on). Disc switches, the rest opens the list inside the same popup.
4. Running in the background: tray programs of other people, rows 40.
5. Power profile; settings, sleep, shut down 36x36 drawn, 44 pressed.
Less height than that: the background rows go under one line with their icons, then the popup scrolls.

## 9. Clock
Badge 20 with the number of unread notices (absent at zero; do-not-disturb sign 18 in its place), two lines of date, time 26. Width is reserved for the longest weekday of the language. 12-hour countries: "8:47 PM", letters 13.
Popup 732 wide, padding 20: notices 400 (four, then scrolling), do not disturb; month 252, cells 36. Under 760 px of width the two stand one under the other.

## 10. TV mode
Well 48, radius 16, sign 22, word 13 w600. Pointer: filled silver. Keyboard: ring. Popup open: 16 %.
If windows are open, a card 372 wide asks first (picture 9); with no windows it goes at once. Escape and a press outside = stay. Repeat of a held Enter is ignored.

## 11. Menu popup
776 wide, 648 high, padding 16, left edge of the panel. Field 44 with the focus; "Continue watching" with three cards 240x135 and links to Films, Shows, Music (drawn 32, pressed 40); programs 7x2, cell 107x110, icon 48; person, lock, shut down (existing leave screen).
- Height of the screen under 728: one row of programs, 538 high (picture 9b); under 620: no cards.
- Typing turns the body into results: films, programs, files, settings; rows 56; Enter acts on the first and says what it does.
- Nothing unfinished: no section, the links stay in the heading of programs.

All popups: radius 20, inner parts 12, 8 above the panel, same glass and edge. Each stands centred over its button, at least 8 from the sides of the screen.

## 12. Three screens
Things leave in one fixed order as soon as the three zones and two gaps of 16 do not fit, and come back in reverse with 24 px to spare: **date, back / forward, word of TV mode, text of the film slot, then the last programs go into "+N"**.

| Screen | Logical | Programs | Result (measured in the mockup) |
|---|---|---|---|
| 1920x1080, 100 % | 1920 | 7 | everything; programs 360 wide, exactly in the middle |
| 1366x768, 100 % | 1366 | 11 | date and the word of TV mode gone (picture 8) |
| 1366x768, 100 % | 1366 | 13 | also the text of the film (8b); no program lost |
| 3840x2160 TV, 300 % | 1280x720 | 7 | everything; programs 60 px left of the middle (9) or exactly in it (9b: nobody watching) |
| 3840x2160 monitor, 150 to 200 % | 2560 to 1920 | | as 1080p |

On the 4K television: clock 78 real px, icons 102, second line 36.

## 13. Keyboard, touch, reader
Super: menu. Super+1..9: programs. `Meta+Alt+P` (stock) puts the focus on the panel, Tab goes left to right, arrows inside a zone, Enter opens, Escape returns. Super+A state, Super+N clock: to be compared with the stock shortcuts (T).
Every cell is at least 48x48. Names: "Firefox, 2 windows, 3 notices"; "Pause, Tears of Steel, 9 minutes left"; "State: 2 people watching, volume 65, wired network". A change of film is announced politely, the minutes are not.

## 14. Motion and cost
Popup 200 ms, fade and 8 px up, `motion.curve.standard`; closes in 100. Plates 100 ms. Floating to solid: Plasma's own 180 ms. "Less motion": fade only. At rest no animation and one timer a minute, in step with the clock.

## 15. Texts
| | ru | uk | en |
|---|---|---|---|
| minutes left | осталось 8 мин | залишилося 8 хв | 8 min left |
| all watched | Медиатека / Фильмы, сериалы, музыка | Медіатека / Фільми, серіали, музика | Library / Films, shows, music |
| new computer | Добавить фильмы / С диска или из сети | Додати фільми / З диска або з мережі | Add films / From a disk or the network |
| field | Фильм, программа, файл или настройка | Фільм, програма, файл або налаштування | Film, program, file or setting |
| heading | Продолжить просмотр | Продовжити перегляд | Continue watching |
| links | Фильмы, Сериалы, Музыка | Фільми, Серіали, Музика | Films, Shows, Music |
| programs | Программы: Закреплённые, Все | Програми: Закріплені, Усі | Programs: Pinned, All |
| foot | Заблокировать, Завершение работы | Заблокувати, Завершення роботи | Lock, Shut down |
| search foot | Enter — смотреть / открыть | Enter — дивитися / відкрити | Enter to watch / to open |
| server | Домашний сервер / Смотрят двое: … / Никто не смотрит | Домашній сервер / Дивляться двоє: … / Ніхто не дивиться | Home server / 2 watching: … / Nobody is watching |
| state | Звук, Яркость, Сеть, Ночной свет, Не беспокоить | Звук, Яскравість, Мережа, Нічне світло, Не турбувати | Sound, Brightness, Network, Night light, Do not disturb |
| background | Работают в фоне | Працюють у фоні | Running in the background |
| power | Питание: обычное | Живлення: звичайне | Power: balanced |
| notices | Уведомления, Очистить, Новых уведомлений нет | Сповіщення, Очистити, Нових сповіщень немає | Notices, Clear, No new notices |
| do not disturb | Само включается во время фильма | Саме вмикається під час фільму | Turns on by itself during a film |
| TV mode | Кинорежим | Кінорежим | TV mode |
| question | Перейти в кинорежим? | Перейти в кінорежим? | Switch to TV mode? |
| its text | Закроются 5 программ. Если есть несохранённые документы, система спросит о каждом. | Закриються 5 програм. Якщо є незбережені документи, система запитає про кожен. | 5 programs will close. If there are unsaved documents, the system asks about each one. |
| buttons | Остаться, Перейти | Залишитися, Перейти | Stay, Switch |

Counts use plural forms of each language ("смотрит один", "смотрят двое", "смотрят 5"). "The system asks about each one" has to be true: check with LibreOffice and Kate before the text ships (T).

## 16. Order of building
Each step can ship alone.
1. **No new applets, the owner sees the difference at once.** `theme/icons.py`: filled signs in both finishes; own icon of the welcome program; `theme/plasma_style.py`: plate 56, radius 20, 82 %, gradient edge, solid version, popups radius 20; clock of 20 px or more; `org.kinolune.tvmode` in the new shape. In the layout script the tray stands in two rows from 52 up: set `scaleIconsToFit`, otherwise keep 50 until step 4 (T).
2. **`org.kinolune.film`.** MPRIS first (the app already publishes it, `clients/flutter/packages/pa_media_session/lib/src/mpris.dart`) plus "Library" / "Add films". Then `continue.json`: the app writes up to three titles (id, title, line, part, minutes, picture, link) to `$XDG_STATE_HOME/kinolune/`; the applet watches the file. Needs a link that opens a title.
   **Done in the app (2027-01-02).** Two files in `$XDG_STATE_HOME/kinolune/`, format in `clients/flutter/app/lib/platform/desktop_panel.dart`: `continue.json` (titles, only while there are any) and `panel.json` (`slot`: `shown`, `off`, `child`; `library`: `ready`, `empty`). Watch the folder: a file is replaced, not rewritten. Links `kinolune://play/<id>` and `kinolune://item/<id>` were there already, and the open window takes them. The app writes the files only where an applet `org.kinolune.*` is installed. Private titles: MPRIS says "Kinolune".
3. **`org.kinolune.tasks`** on `org.kde.taskmanager`. The stock list cannot draw one mark per window from a theme. Until then stock icontasks with our `tasks.svg`.
4. **`org.kinolune.status` and `org.kinolune.clock`** on the modules of plasma-pa, plasma-nm, bluedevil, powerdevil and `org.kde.notificationmanager`. Background programs need a StatusNotifier host; until then the stock tray with only foreign items, as one arrow beside the state.
5. **`org.kinolune.launcher`**: kicker models and KRunner, a D-Bus runner for films.
6. Question before TV mode and the server row (local server API, read when the popup opens; the number on the panel every 30 s).

Rules: one `Backend*.qml` file per private Plasma module; an applet whose module does not load hides and the layout script puts the stock one there; colours from `Kirigami.Theme`, so the way back to Breeze works; `image-test.sh` loads every applet.

Trial before step 1 ends, in the VM: icons stay still between floating and solid; corners press; blur at 82 % on the mini PC; 300 % scale; no 3D; layout script leaves existing users' panels alone or offers the new one.

## 17. What changed in the documents
DECISION section 6 has the new height (56), radius (20), veil (82 %) and the word "Кинорежим"; IMPLEMENTATION, KDE part, names the blocks. The token `accent` of the light theme is no longer `#6E6E6F`: the panel takes its ink from the colour scheme of Plasma.

## 18. What the pictures are not
Chrome draws the glass, not KWin. Frames, Dolphin and Writer are drawings; the Kinolune windows are its real screenshots; films are open films of Blender Studio from the repository.

## 19. Order of the owner, 2027-01-02 (DSN-079): views

The owner likes both the whole panel and the islands: "let us make it possible to switch the view, with animated switching, blocks that move as Apple does it, the glass effect too; for now we do the first variant, but the mechanism of switching at once, then the second, and perhaps more themes later; some modularity".

What it means for the build:
- **Blocks.** Menu, film, programs, state, clock and TV mode are blocks: QML parts that know their sizes, states and popups, and nothing about where they stand or what is under them.
- **A view is a folder**: places of the blocks for each width, plates (one, or one per group), radius, material, motion. No block is changed to add a view. First view: the whole panel (sections 1 to 12). Second: the islands (`feat/DSN-078` concept B, its SPEC is beside the pictures).
- **Switching**: blocks travel to their new places on springs, the plate divides into drops and joins again; no restart of plasmashell, windows and popups stay; interrupted half way it turns back without a jump. "Less motion": at once.
- **Glass**: clear glass with refraction and a light edge where the graphics card can do it, matte blur below that, solid without 3D. Measured, never at the cost of a film.
- Chosen in System Settings and by the right button on the panel, with live pictures; the wallpaper (DIST-059) and the light or dark look are chosen in the same place.

## 19. What came of it in Plasma 6.8.4 (step 1, 2027-01-02)
Tried with `distro/desktop/tests/panel-shots.sh`: KWin and plasmashell in a container, drawn without a graphics card. Pictures: `docs/screenshots/progress/dsn-078/step1-*.png`.

| Assumption | Truth |
|---|---|
| Plate 64 high under a maximised window, no icon moves | **No.** Plasma keeps 56 and moves the plate 8 down to the edge, the icons go with it. Nothing moves sideways. The window gets these 8 |
| Solid under a maximised window | Yes, and also as soon as any window touches the zone of the panel. So 82 % is seen over the wallpaper only, never over a window |
| No shadow there | A weak one stays above the line: Plasma has one shadow for both states |
| One line on top, 12 % | One line, but 26 % (white in light): the edge comes from the same file |
| Corners and the lowest pixels press | The pointer: yes, after the style got side margins for the press (`thick-hint-*`), without them the lower left corner missed the menu. A finger: only on the plate itself, Plasma moves presses of the pointer alone. Applets take the whole 56 (`CanFillArea`) |
| Blur at 82 % | Works. Without 3D Plasma takes the 94 % plate and solid popups by itself. Speed on the mini PC: not measured |
| 150 and 300 % | Right and sharp. An icon is looked up by real pixels, so Kinolune has one drawing for all sizes |
| The tray in two rows from 52 up | One row at 56: it counts the height of the cell, 48, and a row is 26. `scaleIconsToFit` is off, it would make icons of 48 |
| Gradient edge of the plate | Yes, in the corners of 20; the sides between them are even |
| The light plate from the same file | No: white upper edge, line outside and weaker shadow are not colours of the scheme. There is a second Plasma style, `kinolune-light` |
| Icon 34 in the stock list | 32: it rounds. 34 comes with our list |
| Step 52 in the stock list | Yes, by `iconSpacing` -1. Setting the spacing by hand in its settings makes it 56 |
| Marks in the stock list | One window: one mark. Several: a mark and a dot on each side. In use: long. No badge "!": a stronger plate |
| Clock 26 with a small date | Not in the stock one: date is 80 % of the time. A size in points is counted from the real size of the screen, on a television it would be far too small (read in its code, not tried), so the size follows the panel: 27 and 21, weight 400 |
| Open popup: plate 16 % | Plasma draws it itself from `widgets/tabbar.svg`, for our applets as well |
| The layout script and people who have a panel | It leaves their panel as it is, also after an update. Nobody is offered the new one |
| Back to Breeze | The panel stays, its colours and icons change |
| `Meta+Alt+P`, Tab | Works: left to right through all cells. Ring on our cells, a plate 16 % on stock ones |
| "Less transparency", "more contrast" | Not built |

Not tried: a real graphics card, the mini PC, a finger on a real screen, memory and processor at rest.

## 20. What came of the views (DSN-079, 2027-01-02)
Plasma 6.8.4, KWin and plasmashell in a container without a graphics card. Pictures: `docs/screenshots/progress/dsn-078/step2-*`. How to write a block or a view: `distro/desktop/README.md`.

**Which way works.** Our own containment `org.kinolune.panel` (`X-Plasma-ContainmentType: Panel`), not one applet over the whole panel: the blocks stay applets of Plasma with their popups, tooltips, menus and shortcuts, and a stock applet can stand in for a block. With `NoBackground` Plasma gives up its plate, blur and shadow, and ours take their place.

| Question | Answer |
|---|---|
| Shape | One distance field in a shader: rounded boxes and a smooth minimum, one drop for each block. Blocks on one plate have drops that reach into each other, so any plate can divide into any other |
| Blur under the shape | `KWindowEffects` with a region counted from the same field, 0.5 ms for a frame. Plasma takes the blur away when it places the window, ours comes back after it |
| Refraction | An effect of our own beside blur. KWin 6.8 has no way to pass a shape with radii, so the effect has a small Wayland protocol; the shape is applied with the frame it belongs to |
| Plate under a maximised window | The islands join into one strip and the blocks keep their places; the plate is drawn by us, so the line on top is 12 % as designed, without a shadow. The height stays 56 (part 19) |
| Shadow | Inside the window of the panel, 8 px above the plate: the design moves it 12 down, so only the weakest part is cut, and it fades out |
| Motion | Springs with an exact step, 0.46 to 0.5 s of a swing; the front edge of a drop runs ahead, the back one follows; a free end is round as soon as it tears. 60 frames a second in software at 1080p. Turned back half way it turns without a jump |
| Less motion | At once |
| Text on clear glass | Veil 50 % (light 62 %) and the picture behind it is calmed: by formula the second line keeps 4.5:1 over pure white and pure black |

**Cost, drawn by the processor** (6 cores shared with others, so only to compare the rows): KWin while the view changes, per frame, 1080p: clear 15 ms of processor time, matte 15, solid 5. At 4K the processor does not keep 60: 15 to 43 frames a second. At rest every kind: 0.0 %, no frames at all. Memory of Plasma is the same for all three.

Not measured: any real graphics card, the mini PC, a film under the panel, energy on a laptop.

The islands were a rough view then; what became of them: part 25.


## 21. What came of the film slot and the programs (2027-01-02)
Plasma 6.8.4 in a container, pictures `docs/screenshots/progress/dsn-078/step3-*`. Sizes, states and the order of leaving are as in sections 6, 7 and 12.

| Question | Answer |
|---|---|
| Chapters in the popup of the player | MPRIS has none: one line without parts, and no "Chapter 2" |
| "Full screen" | Hardly any player offers it over MPRIS, ours neither. We find its window and enlarge that; no window, no button |
| Wheel | The volume of the stream of that program at the sound server; over MPRIS only for programs without one. With our app the text says it only when a stream was found |
| Film or music | An album makes it music. Of other programs also an artist with "next" or "previous" |
| Previous, next in a film | Only when there is something to go to |
| Badges, `Meta+1..9`, menus | QML cannot ask for them: a small C++ module of ours, `org.kinolune.programs`. Without it the list works, without these three |
| A program with several windows | Pointer: pictures side by side, by names when they do not fit. Press: a list with marks as under the icon; arrows, Enter, Delete |
| Menu of a program | Its own actions, last files, new window, pin, hide, close. Drawn by the style of Plasma: corners of 4 and not 20 |
| The list and the keyboard | One stop of Tab, arrows inside, Up opens the windows |
| At rest and while a film plays | No frames; Plasma and KWin 0.1 % each, one question to the player a minute |

## 22. What came of the state, the clock and TV mode (2027-01-02)
Plasma 6.8.4 in a container; sound, powerdevil, the notification manager and KWrite are real, network and Bluetooth are mocks. Pictures: `docs/screenshots/progress/dsn-078/step3-status-*`. What speaks to what: `distro/desktop/README.md`.

| Design | Truth |
|---|---|
| Sizes, order and texts of sections 8 to 10 | As drawn, also on the islands, in the light theme, in Breeze and at 300 % |
| "Watching: Anna's phone, bedroom" | Only how many: the server tells the computer a number without signing in, no names. Names need a change in the server |
| The number on the panel every 30 s | Once a minute, and only while the server runs here: the rule of one timer a minute |
| A tray host of our own (T) | Not needed. The tray of Plasma stays in the panel unseen and our list asks it. It also brings up the notices: without it nothing would pop up. It costs 2 MB more than the stock tray and clock alone |
| The system asks about each document (T) | True with KWrite, two documents. But Plasma itself ends the session two minutes after the question and loses what was not answered. So the block closes the programs first and leaves only when none is open; no answer or "Cancel" means staying |
| Calendar of Plasma | The month is counted by ourselves (20 lines): no holidays and no calendars of accounts |
| Super+A, Super+N (T) | Both open their popups in the test. Plasma's switcher of activities also asks for Super+A when it is loaded; whether the two meet in a full session is not tried |
| Brightness 0 | Stops at the darkest step, not at dark |
| Notices | A swipe takes one away, a cross with the pointer; the answer field of a messenger is only in the notice that pops up, not in the list |
| Less height | The programs go under one line, then the popup scrolls: seen at 1024x600 |
| At rest | No frames and 0.0 % of the processor in 30 s |

Not tried: real Wi-Fi and Bluetooth, a refused password, a battery that charges, a finger, a screen reader that speaks, a program with a real tray menu, several screens.


## 23. What came of the menu (block `org.kinolune.launcher`, 2027-01-02)
Plasma 6.8.4, in the same container. Pictures: `docs/screenshots/progress/dsn-078/step3-*`. Files of the block: `distro/desktop/README.md`.

| Design | Built |
|---|---|
| Popup 776x648, one row 538, no cards on low screens | As drawn. Without cards there is room for two rows again, also at 1024x600: the popup takes the first of "cards and two rows, cards and one, no cards and two, one row" that fits |
| Results make the popup lower (4b) | **No.** It keeps its height while one types: otherwise the field would move at every letter |
| "All" | Takes the place of the cards too, or sixty programs would scroll in two rows. The links move into the heading of programs |
| Three cards | One to three, as many as the app gives. None for a children's profile or with the switch off |
| Films in the search | Only the unfinished ones from `continue.json`, by the beginning of a word. The last row always offers to look in Kinolune (`kinolune://search`). A runner over the whole library is not built: it would need a door into the library of a locked profile |
| Films, programs, files, settings | In this order. A setting that begins with the text goes before files that only contain it; a sum stands first |
| Links to Films, Shows, Music | `kinolune://library/films`, `/shows`, `/music`, new in the app. An older app just opens its window |
| Escape closes | Yes, also while something is typed, as the foot says |
| Writer, Telegram, qBittorrent among the pinned | They are not in the system. Pinned at first: our programs that are in the image |
| New programs | A silver dot on the icon for three days |
| Tab in the search | The menu of the chosen row: pin, actions of the program, open the folder of a file |

Found on the way:
- `Qt.openUrlExternally` goes through the desktop portal, which asks every time which program shall open a `kinolune://` link. The menu starts the app with the link itself.
- A popup whose size changes while it is coming to the screen can keep the old size in Wayland. The menu looks after it for half a second.

**Time and memory**, drawn by the processor on a shared server, three runs of the menu and three of the stock Kickoff in turn, eight openings each. From the Super key to the first changed picture in the place of the popup: the first opening 322 to 387 ms (Kickoff 299 to 410), the second 34 to 50 (50 to 66), the next ones 13 to 29 (27 to 61). Plasma at rest 267 to 308 MB (259 to 278), after the openings 327 to 341 (323 to 344), after a search 341 to 404 (336 to 361): the spread between runs is as large as the difference. At rest 0.0 % and no frames.

Not tried: a real screen reader, a finger on a real screen, a real graphics card, hundreds of programs, several screens, a person who comes from Kickoff with pinned programs of their own (they are kept by its database, as read in the code).

## 24. The whole (joined 2027-01-02)
All blocks in one panel, view "panel", in the real Plasma 6.8.4; every scene of the concept was made again and laid next to its picture: `docs/screenshots/progress/dsn-078/final-*.png`. Plates, cells, signs, texts and popups stand where they were drawn, most of them to the pixel.

| Was different or wrong | Now |
|---|---|
| Popups 8 or 16 above the panel | 8 everywhere (`Block.hang`) |
| The plate of an open block: of Plasma or ours | Ours everywhere, in the shape of the view |
| Small buttons with radius 8, 10 and 12 | One part, `SignButton`: radius 8, drawn 24 to 36, pressed up to 44. Round ones only in the player, round is play |
| Three marks for "where in the list", one of them never seen (it was cut off) | One, `Scroller`, can be dragged |
| Two readers of the files of the app, two pictures of a film, two parts that can be pressed, three ways to keep texts | One of each, in the module `org.kinolune.panel`. Only the menu keeps its own texts: it has to speak when our module is broken |
| The list kept the icons of the old look after a change of theme until the next login | They change with the theme |
| "Keep on the panel" in the list, "Pin to the panel" in the menu | The same words. What is pinned in the menu appears in the list at once |

Found in a real machine: "System Settings" and "Server Setup" were missing in the menu, in ours and in the stock one before it. TV mode made the list of programs first, from the menu of another desktop, and Plasma took it over. Both now name the same menu (`environment.d/50-kinolune-menu.conf`).

Differences from the concept that stay:
- The plate is a little lighter and has a soft light at the lower edge: that is the clear glass of part 20, not the matte of the mockup. "Matte" in the choice of glass looks like the mockup.
- The badge of notices stands 12 from the date of today; the room for the longest day is left of it.
- Writer, Telegram and qBittorrent are drawn in the concept and are not in the system.

**Against the old panel** (`origin/main` of that day: stock Plasma in our colours), three runs of each in turn, the same packages, the same two windows, drawn by the processor, memory as RSS:

| | Old | New |
|---|---|---|
| Plasma at rest, 60 s | 0.0 to 0.1 % of a processor, 326 to 327 MB | 0.1 %, 300 to 312 MB |
| KWin at rest | 0.0 %, 188 to 191 MB | 0.1 %, 174 to 175 MB |
| Plasma after the menu and the state were opened | 402 to 454 MB | 393 to 440 MB |

So the new panel takes no more memory than the old one; 0.1 % is about one frame in ten seconds.

In a virtual machine (`vm-desktop.sh`, steps tv, switch and login, 2 cores, no graphics card): the panel of a new person is there, the way to TV mode through its last block works by keys with the question in between, 0.08 s of the processor in 30 s at rest, 541 MB. The old panel was not measured there.

Not tried: the same as in parts 19 to 23, above all a real graphics card, the mini PC, a finger and a screen reader that speaks.

## 25. What came of the islands, the page and the motion (DSN-079, 2027-01-02)
The same container, Plasma 6.8.4. Pictures: `docs/screenshots/progress/dsn-079/`.

**Weak points of concept B**

| Concept | Built |
|---|---|
| Dark islands are lost on a dark wallpaper | 7 % of the colour of the text in the veil, the edge 1.5 times stronger: 1.2:1 to the wallpaper instead of 1.1, and a light rim all round. The second line still has 4.7:1 over pure white, by formula |
| Clock 20 | 26, the clock of the whole panel |
| Marks touch the lower edge | 7 above it: they stand in the cell, not under it |
| Programs crowded at the round ends | Cell 52 instead of 48, so 13 from the end to the first icon |
| One popup for state and clock | Two, as in the whole panel: a block does not know its neighbour. They share one island |
| Amber for "needs you" | No: no colour anywhere, as in section 3 |
| Shelf under a maximised window | The islands join into one strip, blocks keep their places; film and TV mode get their plates back |

**What the contract of the blocks lacked.** The view was meant to be a folder only. Three things could not be said, so the contract was mended and not one block:
- `grain`: by how much a block folds. Without it the island of programs was longer than its programs.
- `cellWidth`: a round cell wants more room.
- `shape`: radii, plates and cells used to jump to the new view at once while the glass was still flowing. Now the panel leads them on the same springs.

**Motion.** Swing 0.52 s to the panel, 0.56 to the islands with an overshoot of 1 %; at rest again after about 0.8 s. Drops pull at each other from 64, so a neck is seen where a plate tears and where it joins. Veil and edge go over on springs too. Looked at frame by frame, 15 to 20 times slower: there and back, turned back twice half way, with the popup of the state open (it stays open and in its place), under a maximised window (the strip stays, only the blocks move), when that window is closed, dark and light.

**The page "Kinolune Look"** is a module of System Settings: search finds it, and nobody has to learn a second window of settings. View, glass, dark or light or by the time of the day, wallpaper. Everything counts at once, without "Apply"; the real panel below the window moves. The small pictures are the panel itself in small: the same places and springs, the wallpaper and the colours of this moment, and under the pointer they play the change. The page says honestly what the computer draws: "Glass needs a graphics card with 3D; here it is solid".

Widths looked at: 1024, 1280 (4K at 300 %), 1366, 1920, and 4K at 200 %, in ru, uk and en; Breeze; without 3D.

Not tried: a real graphics card, the mini PC, several screens, a finger, a screen reader that speaks, the live wallpaper with a real film on the page.
