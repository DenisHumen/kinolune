# Kinolune OS — implementation plan for the Apple-style direction

Date: 2026-12-19. Source of truth for every value: `docs/design/os-v3/proposal.md` (sections P-1…P-22, disputes K1…K91). Owner-facing summary: `docs/design/os-v3/DECISION.md`. Mockups: `docs/design/os-v3/mockups/index.html` (PNG in `mockups/png/`, sources in `mockups/src/`, shared CSS with the final values in `mockups/assets/base.css`).

This plan is written for one engineer working surface by surface. Nothing here has been built or measured. Where the plan says a path is **new**, it does not exist in the repository today; every other path was checked against commit `1f4fec5e`.

## How to read it

- Work packages (WP) are ordered. A package lists: goal, files, exact values, acceptance checks, tasks it closes or changes.
- "Gate" means the build or CI must fail when the condition is not met.
- Owner decisions (В1…В28 in DECISION.md §13) block some packages. The plan marks them. Do not decide them yourself: put them into the PR section «Решения владельца».
- Repo rules that apply to every package: one task = one branch `feat/<ID>-slug` in its own worktree, `git commit -s`, PR title with `[<ID>]`, ROADMAP tick in the same PR, check results recorded in `docs/checks/` the same day, no brand assets of Apple, Valve, Proxmox or Fedora, GPL code only as separate system packages (never linked into clients).
- Names banned in strings, identifiers, icon names, token names, package names and D-Bus interfaces: `Big Picture`, `bigpicture`, `big-picture`, `gaming mode`, «админка», `alpha-admin` as a user-facing name. The session is «Режим ТВ» / TV mode, id `tv`, file `kinolune-tv.desktop`.

## Order and dependencies

| # | Package | Blocked by | Closes / changes |
|---|---|---|---|
| WP-0 | Four experiments | nothing | input for DIST-028 ADR, WP-2, WP-3, WP-6 |
| WP-1 | Tokens and contrast pairs | nothing (В17 for the light accent in apps) | part of DSN-022 |
| WP-2 | Boot, GRUB, update, rollback, failure | WP-1, experiments (б) and (в) | closes DIST-037; part of DSN-023 |
| WP-3 | KDE theme stage 1, login, lock, leave, return service, power policy | WP-1, experiment (г), В27 | DSN-023 (KDE part), changes DIST-030 |
| WP-4 | TUI restyle and recovery mode | WP-1 | changes DIST-039 |
| WP-5 | Web admin shell | WP-1, D040P merge, В1, В2, В28 | changes DIST-040; DIST-041 UI rule |
| WP-6 | TV mode system layer | WP-1, experiment (а), DIST-028 ADR | DIST-029, DIST-031, TV half of DIST-030 |
| WP-7 | Graphical installer | WP-1, WP-6 keyboard spec, В7 | new task |
| WP-8 | App alignment | WP-1 | follow-up to DSN-021 |
| WP-9 | ADR, docs, mockups into `design/` | owner sign-off | closes DSN-022 |

WP-9 can be opened first as a docs-only PR so the owner can accept the ADR; it is listed last because its final text depends on the answers to В1, В22 and В27.

---

## WP-0. Experiments (run in parallel with WP-1)

Each one is a short note in `docs/checks/linux/` with what was run, on which image, and the result. No product code.

Results (2026-12-23): `docs/checks/linux/DIST-042.md`; the decision they lead to is the proposed ADR `docs/adr/NNNN-kinolune-os-desktop-edition.md`. In short: (а) Orca reads Flutter in cage, gamescope and KWin; (б) the `script` plugin; (в) yes, `bootc loader-entries set-options-for-source`; (г) Plasma Login Manager.

| Id | Question | Decides |
|---|---|---|
| (а) | Does Orca read a Flutter app inside cage and inside gamescope, inside the login manager, and inside cog (WPE WebKit)? Which accessibility keys do Flutter and Chromium read under Wayland? | Whether WP-6 uses Orca or the fallback (the app speaks focus itself through speech-dispatcher: name, role, state, position, hint — a separate M-size task). WP-6 does not start before this result. |
| (б) | Does the Plymouth `two-step` plugin give the geometry of WP-2 (mark 128 px centred at y = 500, bar 240×4 at y = 628, two text lines at y = 676 and 724) and draw text with a font from the initramfs on the real image? | `two-step` or the `script` plugin with own string code and PNG copies of fixed strings. |
| (в) | Can kernel arguments be changed with `bootc kargs` / BLS without rebuilding the image, and do they survive an update? | How language and early-stage flags reach the boot theme. |
| (г) | Which login manager does the pinned base ship — SDDM or Plasma Login Manager? How are theme, autologin session and session choice set? | The thin wrapper in WP-3; `kinolune-session-select` writes the settings of that manager. Login work does not start before this result. |

---

## WP-1. Tokens and contrast pairs

Files: `design/tokens/semantic.tokens.json`, `design/tokens/palettes/onyx.tokens.json`, `design/tokens/palette.derive.json`, `design/tokens/themes/light.tokens.json`, `design/tokens/density/tv.tokens.json`, `design/tokens/contrast.pairs.json`, `design/scripts/validate-tokens.mjs`, generated outputs via `npm run tokens:build` in `design/`.

### New tokens

| Token | Value |
|---|---|
| `os.boot.bg` | `#000000` |
| `bg.rail` | `#0E0E10` |
| `border.control` | `#6B6B70` (light `#85858B`) |
| `border.control-on-selected` | `#96969C` |
| `glass.chrome` | `#141416` at 76 %, blur 30 px, saturation ×1.2 |
| `glass.chrome-dense` | `#141416` at 82 %, blur 30 px, saturation ×1.2 |
| `glass.clear` | veil `#08080A` 20 %, blur 12 px, saturation ×1.4; description must carry the K71 condition (player bar only, over the player's own dim ≥ 25 % black) |
| `glass.{clear,thin,regular,thick}.backdrop-cap` | 0.50 / 0.55 / 0.60 / 0.70, multiplier on sRGB-encoded backdrop values |
| `glass.highlight.max` | 0.10 (regular and thick only) |
| `glass.tab.selected-fill` | text at 10 % |
| `glass.light.*` | `#FDFDFF` at 76 / 82 %; `glass.light.label` `#1A1A1B`; `glass.light.label-secondary` `#3A3A40`; `glass.light.fallback` = light tray colour with a `#1A1A1B` 24 % border |
| `status.on-glass` | `#F4F4F5` |
| `status.off-raised` | `#96969C` |
| `status.error-on-selected` | `#F0A3A3` |
| `focus.label-secondary` / `focus.label-tertiary` | `#3A3A40` / `#5D5D62` |
| `focus.highlight.rest` | 0.12 |
| `focus.idle-dim` | 0.80 |
| `focus.scale.{row,tile,button,key}` | 1.02 / 1.03 / 1.05 / 1.06 |
| `os.wallpaper.text-zone-max` | `#2A2A2D` |
| `kde.selection` | `#66666C` (light `#6E6E6F`) |
| `ansi.blue` / `ansi.magenta` / `ansi.cyan` / `ansi.bright-black` | `#7FA6D9` / `#B79AD6` / `#78BDBD` / `#7C7C82` |
| `motion.dense.{press,hover,pop,panel,out}` | 100 / 120 / 180 / 240 / 140 ms |
| `motion.duration.system` | 900 ms |
| `motion.focus.repeat` | 120 ms |
| `motion.scroll.{focus,repeat}` | 200 ms standard / 120 ms linear |
| `motion.spinner.period` | 1000 ms |
| `motion.edge-bump.{offset,duration}` | 6 px / 200 ms |
| `motion.overlay.{in,out,offset}` | 300 / 200 ms / 32 px |
| `motion.stagger.{step,rows,rise}` | 40 ms / 3 / 12 px |
| `motion.boot.{mark-in,bar-delay,bar-in,mark-out,home-in}` | 400 / 800 / 200 / 300 / 500 ms |
| `motion.session-switch.fade` | 300 ms |
| `motion.reduced.crossfade` | 200 ms |
| light `focus.ring`, inversion, selection | `#1A1A1B`; `#1A1A1B` with label `#F3F3F7`; `#1A1A1B` at 16 % |

### Changed tokens

- `glass.*.fallback` → solid `#1F1F21` with a `#F4F4F5` 24 % border (today translucent).
- `scrim.modal` → `#040406` at 64 %.
- TV display type 76/96 → 76/84; TV scale is 76/84, 57/66, 48/56, 38/46, 31/38, 29/36 (paragraph 29/40), 25/32, 23/30.
- Light theme: accent `#1A1A1B` with label `#F3F3F7`; statuses `#2F6E42` / `#7A5A10` / `#A34446`; glass shadow `#1A1A1B` at 12 / 16 / 20 %. The existing `focus.ring {color.lune.600}` in `themes/light.tokens.json` becomes `#1A1A1B` — this touches the apps and needs В17.
- Do not change `focus.specular-opacity` (0.25) and `focus.tilt-max`: the tvOS app keeps them for the touch remote.

### Contrast gate

`contrast.pairs.json` today holds plain text/background pairs. The new pairs are composites: glass veil over a worst-case backdrop, with the backdrop cap, with the flat highlight, with a state fill on top. Extend `validate-tokens.mjs` so a pair can declare a stack of layers (`backdrop`, `cap`, `veil`, `highlight`, `fill`) and compute the resulting background before the WCAG ratio. The council's numbers were computed by formula in `docs/design/os-v3/calc/contrast_v5.py`, `v4calc.py`, `v5calc.py`; port the same arithmetic (cap = multiply sRGB-encoded values; highlight = white layer over the veil) and check that the gate reproduces the figures below to two decimals before trusting it.

Pairs to add, with the expected ratio (minimum 4.5 for text, 3.0 for figures, rings and control edges):

| Pair | Expected |
|---|---|
| `#F4F4F5` on clear / thin / regular / thick over white | 5.10 / 6.27 / 5.13 (under 10 % highlight) / 5.12 (under 10 % highlight) |
| `#F4F4F5` on chrome / chrome-dense over white | 7.75 / 9.67 |
| `#C7C7CC` on chrome / chrome-dense over white | 5.06 / 6.31 |
| `#C7C7CC` on thick over `scrim.modal`, under 10 % highlight | 6.88 |
| `#F4F4F5` on the selected tab on thin over white; on the temporary 68 % veil | 4.96; 5.16 |
| selected-tab edge (text 56 %) against thin over white | 3.19 |
| status figure `#F4F4F5` on thin over white | 6.27 |
| status figures ok / attention / error / `#96969C` on thick over scrim under highlight | 5.37 / 5.85 / 3.99 / 3.94 |
| same on a quick-menu tile (text 8 %) | 4.26 / 4.63 / 3.16 / 3.12 |
| same on chrome-dense over white | 4.93 / 5.37 / 3.66 / 3.61 |
| same on chrome over `#F4F4F5` (worst own-UI backdrop) | 4.12 / 4.48 / 3.06 / 3.02 |
| figure `#F4F4F5` under a state fill: chrome over `#F4F4F5` 8 %; chrome over white 8 % and 16 %; chrome-dense over white 8 % | 6.52; 6.28 and 5.12; 7.70 |
| coloured figures on chrome-dense over scrim, hover 8 % over white; selected 16 % over white | 5.92 / 6.44 / 4.39 / 4.34; 4.58 / 4.98 / 3.40 / 3.35 |
| `#C7C7CC` on chrome-dense over white under 8 % fill | 5.02 |
| error word `#F0A3A3` on the selected row: rail / shelf / tray | 6.31 / 5.85 / 5.07 |
| error figure `#E07A7A` on the selected tray | 3.50 |
| «off» figure `#96969C`: selected floor / selected shelf / tray under hover / shelf under hover | 4.62 / 3.99 / 4.48 / 5.14 |
| control edge `#96969C` on selected shelf `#38383A`; on tray under hover | 3.99; 4.48 |
| control edge `#6B6B70` at rest on floor / shelf / tray (rail lies between floor and shelf) | 3.78 / 3.47 / 3.10 |
| `#C7C7CC` on the tray under hover | 7.82 |
| text on the focus fill `#F4F4F5`: `#3A3A40`, `#5D5D62` | 10.28, 5.96 |
| leave-screen caption `#F4F4F5` over scrim over a white window | 5.86 |
| `#C7C7CC` and `#F4F4F5` on wallpaper text zone `#2A2A2D` | 8.50 and 13.02 |
| light glass: `#1A1A1B` and `#3A3A40` over `#08080A` at 76 / 82 % | 9.80 / 11.39 and 6.36 / 7.40 |
| light ring `#1A1A1B` on every light surface | ≥ 12.7 |

Not computed by the council and therefore part of the light-theme gate (В3). Computed in DSN-052, all pairs are in `contrast.pairs.json`; the darkest backdrop under light glass is `#08080A`, a state fill is `#1A1A1B` at 8 % (hover) or 16 % (selected):

| Light pair | Ratio | Rule |
|---|---|---|
| control edge `#85858B` under hover / selected on base, elevated, elevated-2 | 2.83, 3.08, 2.70 / 2.39, 2.60, 2.28 — fails | the edge becomes `#5D5D62`: 5.05, 5.50, 4.81 / 4.26, 4.64, 4.07 (light `border.control-on-selected`) |
| status figures ok / attention / error on opaque selected rows | ≥ 3.81 / 3.96 / 3.76 | keep their colour |
| the same on light chrome (76 %): rest; hover; selected | 3.45 / 3.59 / 3.41; 2.98 / 3.10 / 2.95; 2.56 / 2.66 / 2.53 | coloured only at rest; under any fill the figure is `#1A1A1B` (8.47, 7.26) |
| the same on light chrome-dense (82 %): rest; hover; selected | 4.01 / 4.17 / 3.96; 3.45 / 3.59 / 3.41; 2.95 / 3.06 / 2.91 | coloured at rest and under hover; selected — `#1A1A1B` (8.37) |
| `#3A3A40` on chrome / chrome-dense, selected | 4.72 / 5.43 | allowed |

### Acceptance

- `npm run check` in `design/` passes; generated outputs are refreshed (`npm run tokens:build`).
- The gate reproduces the table above; a deliberately broken pair makes it fail.
- Flutter goldens are refreshed for the changed fallback and scrim (full-flavour goldens need `--dart-define=KINOLUNE_FLAVOR=full`).

---

## WP-2. Boot, GRUB, update, rollback, failure (DIST-037)

Files — all **new** unless noted:

- `distro/rootfs/usr/share/plymouth/themes/kinolune/` — theme files, mark PNG at 128 px and ×2, bar frames.
- `distro/rootfs/usr/share/kinolune-os/boot-strings/{ru,en,uk}.conf` — early-stage strings.
- `distro/branding/gen-boot-font.py` — builds «Kinolune Boot» (Inter Medium, `opsz` 24, `tnum`), subset = glyphs of the three string catalogues plus U+0020–007E, U+00A0, U+202F and `« » „ “ ’ ʼ — – … · № % °`.
- `distro/branding/gen-grub-theme.py` and `distro/rootfs/usr/share/grub/themes/kinolune/{ru,en,uk}/` — gfxmenu theme and the pre-rendered caption PNGs.
- `distro/rootfs/usr/lib/dracut/dracut.conf.d/50-kinolune-plymouth.conf` — pulls the theme, the FreeType label plugin and the font into the initramfs.
- existing: `distro/Containerfile`, `distro/packages.txt` (add `plymouth`, the label plugin, Terminus console and GRUB fonts), `distro/tests/branding.sh`, `distro/tests/iso-boot.sh`, `distro/tests/vm-greenboot.sh`, `distro/updated/internal/agent` (sends the update strings), `distro/installer/internal/install` (writes kargs and the GRUB theme variant).

### Values

- Frame: background `#000000`; mark 128 px, centre at y = 500 on a 1080-line canvas, ×2 at 4K; bar 240×4, radius 2, top at y = 628, track `#3B3B3B`, fill `#F4F4F5`.
- Text: line 1 at y = 676, 29/36 w500 `#F4F4F5`; line 2 at y = 724, 25/32 w500 `#96969C`; Esc hint 23/30 `#8F8F95`. Font «Kinolune Boot».
- Motion: mark fades in over 400 ms (decelerate); bar appears after 800 ms over 200 ms; bar updates at most 30 times a second. Geometry and colours are mandatory, motion is desirable; allowed fallback — mark and bar appear at once.
- Normal boot: no words; after 30 s — «Запуск…». Esc shows the log. `--retain-splash`. No sound. Boot must not get more than 1 s slower.
- Shutdown and restart: the mark only, no bar, no words.
- Update: (1) on shutdown — «Установка обновления {v}…» and «Осталось около {n} минут. Не выключайте питание», bar 0–100 %; minutes are rounded up, never grow; below 60 s — «Осталось меньше минуты»; the estimate is the median of the last three installs; until three samples exist the second line is only «Не выключайте питание». (2) next boot — normal frame, then «Проверка обновления…» with the indeterminate bar until the greenboot verdict, at most 20 s (В9). (3) one notification in the session.
- Rollback: «Возврат к прошлой версии…» / «Файлы и настройки на месте», indeterminate bar. The reason goes to the session notification: «Обновление {v} не запустилось».
- Indeterminate bar: a 48 px segment, period 1.6 s, linear, always with a text line. With `kinolune.reduce_motion=1` it is a filled static track.
- Failure, level A: one phrase under the indeterminate bar. Level B: instead of the dracut shell the TUI starts in recovery mode (WP-4).
- Language and flags: all three languages live in the initramfs; language and flags come from kernel arguments (`locale.LANG=`, `kinolune.reduce_motion=1`, `vconsole.font=`) written by the installer and the settings service; no argument → English. The initramfs is never rebuilt on the machine.
- Kernel console palette: `vt.default_red/grn/blu` from the grey ANSI palette (colour 0 = `#08080A`, colour 8 = `#6B6B70`). Console font `ter-v16n` below 1920 px wide, `ter-v24n` for 1920–3839, `ter-v32n` from 3840.
- GRUB: `timeout 0`, hidden menu, shown on Shift / Esc / F8 and after a failed boot. After a failed boot it waits 5 s and boots the default entry; any key stops the countdown. Theme: background `#000000`, mark 64 px, list 800 px, row 56 px, radius 12, selected row `#F4F4F5` with `#08080A` text, other rows `#96969C`. Entry titles are whatever ostree/bootc generates — do not rewrite or translate them. The caption («Вторая строка — прошлая версия» / "The second entry is the previous version" / «Другий рядок — попередня версія») and the key line are PNGs. `GRUB_GFXMODE=1920x1080,auto`. The theme must work with GRUB's built-in font; Terminus Bold 24 is an improvement only if signed GRUB loads it. Fallback — a two-colour text menu.

### Gates and acceptance

- Gate: image build fails if the built initramfs lacks the FreeType label plugin or the «Kinolune Boot» file (check the initramfs file list).
- Gate: every glyph of every early-stage string exists in the font file.
- QEMU screenshots (`distro/tests/iso-boot.sh`, new `distro/tests/boot-frames.sh`): boot shows only the mark and the bar, no kernel or systemd text; the mark centre is at y = 500 ± 1 and the bar top at y = 628 ± 1; update shows the bar and the two lines; Esc shows the log.
- Boot time delta ≤ 1 s against the previous image (same VM, three runs, median).
- A test catches a time-estimate error above 25 %.
- 60 s after an update boot without input: silence (no voice prompt).
- Not verified by the council and must be checked here: the theme, PNGs and fonts under Secure Boot; `menu_auto_hide` with the static `grub.cfg` from bootupd; the `(ostree:N)` suffix; `GRUB_GFXMODE` at 4K; holding the last frame between Plymouth, the login manager and the compositor.

Closes DIST-037. Its `deps` line lists DSN-022; the ADR from WP-9 satisfies it.

---

## WP-3. KDE desktop stage 1, login, lock, leave, return to TV mode (DSN-023, DIST-030)

Blocked by experiment (г) for the login part and by В27 for the panel layout. The repo has no desktop packages today (`distro/packages.txt` is a server set); this package adds the desktop image variant or layer — coordinate with the DIST-028 ADR.

Files — all **new**:

- `distro/desktop/look-and-feel/app.kinolune.desktop/` and `app.kinolune.desktop.light/` — global theme packages.
- `distro/desktop/color-schemes/Kinolune.colors`, `KinoluneLight.colors` — generated from `design/tokens` by a new `design/scripts/kde-build.mjs`.
- `distro/desktop/plasma-style/kinolune/` with an `opaque/` layer.
- `distro/desktop/qml/` — shared QML components: login card, password field, session segments, power capsules, leave tiles; thin wrappers `sddm/` or `plasma-login/` (after experiment (г)), `lockscreen/`, `logout/`, `ksplash/`.
- `distro/desktop/wallpapers/gen-wallpapers.py` — «Серп», «Затмение», «Оникс», vector, 3840×2160 and 5120×2880, dark and light.
- `distro/desktop/icons/` — stage 1: 40 icons; app tiles are a superellipse (n = 5) `#141416` with a `#F4F4F5` 16 % edge.
- `distro/desktop/defaults/etc/xdg/` — kwinrc, kdeglobals, plasma layout script, powerdevil and logind defaults, Konsole profile, Dolphin places.
- `distro/shelld/` — Go module `kinolune-shelld` (MPL-2.0): user service, D-Bus, polkit; and `distro/shelld/cmd/kinolune-session-select`.
- `distro/rootfs/usr/share/wayland-sessions/kinolune-tv.desktop`.

### Values

- Colour scheme: Window / Header `#141416`, View `#08080A`, alternate `#0E0E10`, Button / Tooltip `#1F1F21`, text `#F4F4F5`, inactive `#96969C`, link `#C7C7CC`, Selection `#66666C` with `#F4F4F5` text (light `#6E6E6F` / `#FDFDFF`), Focus `#F4F4F5`, Complementary `#040406`, statuses `#7FBF8E` / `#D9B36A` / `#E07A7A`.
- Window (stage 1 = stock Breeze decoration with our scheme): radius 12, 1 px edge at 12 %, shadow `0 24 64` at 55 % (inactive `0 12 32` at 45 %), title bar 36 px `#141416`, title centred w600, buttons on the right, snap gap 8, maximised — radius 0. A red Breeze close button on hover is acceptable at stage 1.
- Panel: one floating panel at the bottom, height 52, margin 8, radius 16, `glass.chrome`, inner padding 4. Left: launcher cell 44×44 with the «grid» icon (20 px drawing in a 22 px box). Centre: 44×44 cells, plate radius 12, app icon 32 px, gap 8; a 4×3 dot under a running app, a 14×3 bar under the active one. Right: tray 32×32, clock, capsule «Режим ТВ» 36 px high (accessible name and tooltip «Вернуться в режим ТВ»). Status figures on the panel are `#F4F4F5` (`status.on-glass`). Popups, menus, tooltips and notifications: `glass.chrome-dense`, radius 16 (tooltip 8), rows inside radius 8. No top bar, no global menu, no magnifying dock.
- KWin: blur strength 10 of 15, noise 0 (up to 2 only if banding is visible on hardware); windows opaque; no Kvantum, Aurorae or third-party effects; wobbly windows, magic lamp, fall apart, slide, bouncing launch feedback and hot corners off; window open from 0.96 over 200 ms, close 150 ms, desktop switch 300 ms; software rendering turns animations and blur off.
- Fonts: Inter Variable 9.75 pt (13 px), small 8.25 pt, window title 9.75 pt w600, mono 9 pt, Konsole 10.5 pt; if Qt renders fractional sizes badly — 10 pt. Grey antialiasing (`rgba=none`), light hinting. Cursor Breeze 24 px (36 on a TV). Plasma scale on a TV: 150 % at 1080p, 300 % at 4K.
- «Размер текста» on the desktop changes the font, not the screen scale: 100 % → 9.75 / 8.25 pt; 115 % → 11.25 / 9.5; 130 % → 12.75 / 10.75; 150 % → 14.75 / 12.5.
- Login: wallpaper sharp; card 368 px, radius 24, centre at 45 % of the height, rises 16 px over 500 ms; baked glass (blur 30 px, saturation ×1.6, cap ×0.6) — blurred copies for every shipped wallpaper and resolution are made at image build; a non-shipped background → solid `#1F1F21`. Avatar 96; name 22/28 w600; password field 280×36 capsule; segments «Режим ТВ» and «Рабочий стол» visible at once; below the card «Сон», «Перезагрузить», «Выключить» as 44 px capsules with labels. Login and lock always use the default system wallpaper.
- Lock: time 76/84 w600 tabular, date 22/28 w500 `#C7C7CC`, «now playing» row 440×72 radius 16, same password field.
- Leave: `scrim.modal`, no blur; one caption line for the focused tile, 15/20 w500; tiles 176×136, radius 24, gap 16, matte `#1F1F21`: «Режим ТВ», «Сон», «Перезагрузить», «Выключить», «Выйти» (no «Выйти» on the autologin image); capsule «Отмена» 44 px below; focus starts on «Режим ТВ»; no countdown; fully operable with arrows, OK and Back, including a gamepad D-pad.
- ksplash and session switch: the «mark and line» frame on `#000000` with the indeterminate bar and the session name («Запуск рабочего стола…», «Запуск режима ТВ…»); fade out 300 ms, fade in 500 ms; target ≤ 6 s, limit 10 s.
- Return to TV mode without a keyboard: `kinolune-shelld` in the desktop session catches Home held 0.8 s on the remote (or the second CEC binding), the centre gamepad button held 0.8 s, and `Super+Esc`; each opens the leave screen focused on «Режим ТВ». The service catches the gesture, not the panel.
- Power: «Сон» everywhere = blank the screen and put the TV on standby; real suspend is a separate setting; auto-suspend and hibernation off; no auto-lock on the autologin image; idle blanking follows «Сон при простое» (default 30 minutes, В24). Restart and shutdown pass the same «someone is watching / a recording is running» check in `kinolune-shelld`, dialog focused on «Отмена».
- Wallpaper gate: in the rectangles of the clock, date, «now playing» row and labels under the login card the wallpaper is not brighter than `#2A2A2D`; the generator checks every shipped size and fails otherwise. Field and disc ≤ `#1C1C1F`; crescent edge from `#96969C` to `#141417`, sharp. В20 decides whether «Серп» or plain «Оникс» is the default.
- Dolphin: sidebar 240, row 32, «Медиатека» and the server in Places, a fill bar on disks. Konsole: profile «Kinolune», background `#08080A` without transparency, padding 12, palette with `ansi.*`. fastfetch does not start by itself.
- High contrast = stock Breeze High Contrast. «Меньше движения» in KDE = animation speed 0.
- Accessibility on the desktop: no own KCM in v1; a shortcut «Специальные возможности» opens the Kinolune page. Sync is one-way: the service applies the store (`/etc/kinolune/accessibility.conf` plus user overrides) at login and on change.
- Languages: Plasma and KDE app language packs for ru, en, uk in the image. Our glossary is mandatory only on our own surfaces.

### Scope rule

The «desktop» density numbers, the ban on red fills and the type scale are normative only for our own surfaces (Plasma style, login / lock / leave QML, ksplash, the capsule widget, and from stage 2 the window decoration). Qt and GTK apps keep stock Breeze metrics; a mismatch there is not an acceptance defect.

### Acceptance

- Screenshots of desktop, login, lock, leave in ru / en / uk, dark and light, recorded in `docs/checks/linux/`.
- One setting returns stock Breeze.
- Switching sessions both ways without a reboot in ≤ 10 s (DIST-030 done-when); after a reboot the session from «Что открывать первым» opens.
- Return to TV mode works from the remote and from the gamepad with no keyboard attached.
- Glass budget in the default layout at rest plus one popup (an acceptance rule for the theme, not a runtime limit).
- Not verified by the council: panel radius and margin API, decoration rounding API, blur saturation, fractional point sizes, CEC and gamepad input inside a Plasma session, selection colour in GTK / Electron / Flatpak apps, Fedora package names for Terminus and JetBrains Mono NL.

Stage 2 (after stage 1 ships, needs В10): `kinolune-decoration`, a Breeze fork (GPL-2.0-or-later) as a separate RPM; window buttons — circle 24 in a 28×28 area, 12 px glyph always visible (own drawing, stroke 1.25 px), hover = 16 % circle on all three; if its build fails the image falls back to stage 1.

Changes DIST-030: the task text says «ярлык „Вернуться в Kinolune“ на рабочем столе» and compares to another distro's wording; replace with the service-based return and the names above. DSN-023 keeps its scope; its GRUB and Plymouth part moves to WP-2.

---

## WP-4. TUI restyle and recovery mode (DIST-039)

Files: `distro/installer/internal/tui/{view.go,model.go,i18n.go,env.go}` and `testdata/` (existing); the management TUI of DIST-039 (new, same module family); recovery entry point in the initramfs (new dracut hook under `distro/rootfs/usr/lib/dracut/`).

- Three tiers: bold, normal, dim. Focus = the whole row inverted (`#F4F4F5` under `#08080A`), marker `> ` and a real cursor. Colour only on statuses and always with a word.
- Glyph set: `─│┌┐└┘├┤┬┴┼ ● ○ ■ ▲▼►◄ ←↑→↓ █░` and ASCII; spinner `| / - \`; no emoji, Braille, Nerd Font or ASCII logo. Gate: a script checks every glyph of the TUI string catalogue against `ter-v16n`, `ter-v24n`, `ter-v32n`.
- Installer: one column, no frames. Management: menu 24 cells, one `│` line, content, key line `↑↓ выбор · Enter открыть · Esc назад`. Minimum 80×24, an 80-column block centred. System name bold in the first line. One shared progress bar with percent and time. At most 8 updates a second, no «typing» effect, no bell.
- Status: `●` ok, `▲` attention, `■` error, `○` off, with the words «В порядке», «Требует внимания», «Не работает», «Выполняется», «Состояние неизвестно». `--plain`, `NO_COLOR`, `TERM=dumb`, serial: `[ok] [!!] [xx] [..] [--]`, one question at a time, no countdowns.
- Disk erase in the TUI is confirmed by typing the disk name.
- Recovery mode replaces the dracut shell: title, reason in one or two sentences, up to three actions with the safe one first, code = string key, `kinolune.com/help/<key>`, `L` — log, `T` — terminal. Auto-action: 30 s countdown, any key stops it for good, safe action only (boot the previous version), once; after a second failure the screen waits for a person. The line «Любая клавиша останавливает отсчёт» is on screen.
- One string file per language shared by the web admin and the TUI; key = error code.

Acceptance: terminal snapshot tests at 80×24 and 200×60 (DIST-039 done-when), `--plain` snapshots, the glyph gate, a recovery snapshot.

Changes DIST-039: adds the recovery mode, the `--plain` contract and the glyph gate to its scope.

---

## WP-5. Web admin shell (DIST-040)

Blocked by В1 (the Proxmox-like layout line in `docs/design/distro-ui-bar.md`), В2 (task log placement) and В28 (search). DIST-040 as written also asks for an SVG refraction filter in the web; the council recommends no lens in the web (В22).

Another agent is rebuilding this UI in the worktree `.claude/worktrees/D040P` from a Proxmox-like spec. Do not edit that worktree. Start this package after its PR merges.

Survives from that work: object model, routes, `data-testid`, the store with 10 s polling, the route generation token, `busy()`, the 15 s timeout, the list of 42 defects, the accessibility checklist, `<dialog>`, the 4 px grid, five surfaces, the lamp, `#6B6B70`, matte tables, the copy (with the edits below). Replaced: the shell — tree with disclosure, docked header, tab strip, panel title bars, breadcrumbs, pulsing skeletons.

Cheap changes worth asking the other agent to take now: radii 8 / 12 / 16 / 24; control height 30 → 28; `motion.dense.*` names; static skeletons; glass 76 / 82 % without `brightness(1.06)`; fallback `#1F1F21`; `nav` and `aria-current`; the copy edits; woff2 fonts served by the daemon.

Files: `distro/admin/internal/webui/static/{index.html,app.css,tokens.css,icon.svg}`, `static/js/{app.js,ui.js,pages.js,api.js,i18n.js}`, `static/i18n/{ru,en,uk}.json`, `distro/admin/internal/webui/webui.go` (serve fonts), new `static/fonts/` (Inter and JetBrains Mono NL Regular woff2 subsets, Latin and Cyrillic, `font-display: swap`). `tokens.css` is generated from `design/tokens`.

### Values

- Units `rem` (13 px = 0.8125rem). Text 13/20; minimum 12/16; page title 22/28 w600 −0.005em; section 18/24 w600; capsule name and dialog title 15/20 w600; controls 13/20 w500; group label 13/20 w600 `#96969C`; table header 12/16 w500 `#96969C`; identifiers mono 12/16. `--mono: "JetBrains Mono NL", ui-monospace, monospace`; no other vendor font names in the stack; ligatures off.
- Sidebar: docked, 264 px, `bg.rail`, 8 % seam; mark 20 px and «Kinolune OS»; server card 52 px (or a «Кластер» group when there is more than one node — the DIST-041 rule); groups «Хранилище» (pools with lamp and size, «Общие папки») and «Система» (Службы, Сеть, Обновления, Пользователи, Доступ, Задачи). Group label: 20 above, 4 below. Row 32, radius 8, gap 2, icon 16 px. With attention or error the row shows the status word in the status colour instead of the size. `nav`, `aria-current`. Hidden with a button and `Ctrl+\`.
- Top: sticky zone 52 px, no fill; exactly two capsules 36 px, `glass.chrome`, buttons inside 28. Left: sidebar button; after scroll — lamp, name 15/20 w600, key fact. Right, segments split by 8 % dividers: search 220 px (`/`), task segment, at most two buttons (primary silver, on the right), «···», account. Under the capsules a scroll edge: blur 10 px and a 72 px mask (mask only under `prefers-reduced-transparency`).
- Compression order of the top: key fact hides → search collapses to a 28 px button (always below 1280 px) → task label hides, ring and percent stay → second button moves into «···» → name truncates. Primary button, account and the name never disappear.
- Page rhythm from the window top: zone 0–52; title y 60–88; fact line 92–112; section switch 128–156 (28 px, radius 8, segment radius 6, up to 5 segments then «Ещё»); first group label 172–192; table header 200–232. Horizontal margin 24. Grid `minmax(0,1fr)` + 320, gap 16, max 1600; below 1280 px the 320 column goes under the main one.
- Tables: container `#141416`, radius 12, no vertical lines, header 32, row 32 (44 for touch), first cell a real link, chevron or «···» 28 px at the end, numbers right-aligned tabular. Selected row `bg.selected` (16 %); second level on it `#C7C7CC`; a selected row does not change fill under the pointer. Settings: row groups, radius 12, row 40 (52 with a hint), 8 % divider inset 16, form column up to 720 px. Disk bays radius 4.
- Tasks: a segment in the right capsule only while something runs (16 px ring, label, percent). Success: 4 s of «Готово: {имя}», then gone (140 ms). Failure: stays with the error figure and «Не удалось: {имя}» until the popover or the page is opened. `role=status`, failure duplicated with `role=alert`, percent announced at most every 25 %. Popover 368 px with the last 4–6 tasks. On a phone — a floating 52 px capsule at the bottom, solid `#1F1F21`.
- Status on glass (K88, K91): at rest figures keep their colour on chrome over own UI; under any state fill on chrome and on chrome-dense without a scrim the figure is `#F4F4F5`; on chrome-dense over the scrim colour stays. The status word on glass is never coloured. Inside a capsule segment labels are primary colour.
- Dialogs: sheet 480 px (wizard 560), radius 24, padding 24, `glass.chrome-dense` on `scrim.modal`, buttons bottom right; destructive confirmation 360 px, Enter does nothing, focus on «Отмена». Menu: one component, radius 16, item 32 (44 touch). Toasts: bottom right (top on a phone), solid `#1F1F21` with a 24 % border and a shadow, radius 16, width 340, no `backdrop-filter`; errors do not disappear by themselves.
- Glass budget: the sticky zone is one blur region plus at most one temporary layer; ≤ 20 % of the area at rest; under the scrim all lower glass is solid; below 768 px only the top 60 px zone blurs.
- Responsive: ≥ 1280 sidebar + content + 320 column; 1024–1279 column under the main one; 768–1023 overlay sidebar 264 px (`glass.chrome-dense`, scrim, Esc and outside click close, focus trapped and returned, content `inert`); < 768 top zone 60 px with a round 44 px Back button and a 44 px capsule («···», account), primary button full width as the first content row, drill-down navigation from the server state, section rows 48, margins 16, targets 44, bottom sheets radius 24 with a handle, solid.
- Search is «go to object»: a client-side filter over objects already in the store, no server requests; up to 8 rows with lamp and type; Enter opens, Esc closes and returns focus; empty result «Ничего не найдено».
- Keyboard: `/`, `g`+letter, `?` (can be turned off), a skip link, `forced-colors`. Ring 2 px, gap 2 px, `:focus-visible` only.
- Motion: `motion.dense`; skeletons static; one 16 px spinner per screen (1000 ms, linear).
- Copy edits: Reboot server → Restart server; task state Error → Failed / «Не выполнено» / «Не виконано»; `err.load` → «Couldn’t load the page» with «Try again» / «Повторить» / «Повторити»; «Статус неизвестен» → «Состояние неизвестно»; «Откатить» → «Вернуть прошлую версию»; «Снять админа» → «Отнять права администратора»; «Сервисы» → «Службы»; «узел» only when there is more than one node.
- Light theme ships only after four state screenshots and the light glass pairs pass the contrast gate (В3); until then dark only, but built on semantic variables.

### Acceptance

- At 1440×900 the first data row of a table starts no higher than y = 232; on a page without a switch — 188.
- Screenshots: desktop, tablet, phone; ru / en / uk; recorded in `docs/checks/`.
- 200 % zoom and 320 px width without horizontal scroll.
- Lamps are distinguishable on a 1× greyscale screenshot and under a deuteranopia simulation; if not — the lamp becomes 10 px.
- The existing DIST-040 done-when (all pages ported, e2e in QEMU, keyboard and 4.5:1) still holds.

Changes DIST-040: «дерево слева, вкладки», «журнал задач внизу» and «SVG-фильтр преломления» are replaced by the shell above, subject to В1, В2, В22. Changes `docs/design/distro-ui-bar.md` and `docs/design/admin-v2.md` in the same PR.

---

## WP-6. TV mode system layer (DIST-029, DIST-031, TV half of DIST-030)

Blocked by experiment (а) and by the DIST-028 ADR (compositor and session scheme; В21).

Files: `clients/flutter/app/lib/tv_mode/` (existing: `tv_mode.dart`, `gamepad_input.dart`, `pad_actions.dart`) — add `quick_menu/`, `notices/`, `dialogs/`, `keyboard/`, `device_settings/`; `design/flutter/pa_design/lib/src/{glass.dart,liquid_glass.dart,motion.dart,performance.dart}` and `shaders/liquid_glass.frag` (add the backdrop-cap uniform; nothing else changes in the shader); `distro/shelld/` (from WP-3) — D-Bus surface to NetworkManager, PipeWire, BlueZ, libcec, logind and `alpha-updated`; session files under `distro/rootfs/usr/share/wayland-sessions/` and a systemd user unit for the session.

### Values

- Session: Kinolune (Flutter, `TvMode`, ADR-0257) full screen; compositor gamescope with cage as fallback after a 5 s failure and in CI. Quick menu, notifications, dialogs and keyboard are layers inside the app. Crash: restart ≤ 2 s on the mark frame (`#000000`); three crashes in 60 s → a screen with «Перезапустить» and «Открыть рабочий стол».
- Canvas 1920×1080 logical; physical = output resolution; blur at quarter resolution. Safe area 80 / 60.
- Top chrome, band y 60–124, one blur region: profile 64 on the left; tab capsule in the centre — height 64, padding 8, tab 48 with 28 px side padding, label 29/36 w500, at most 6 tabs, thin with the lens; right capsule thin without the lens: «Поиск» and «Настройки» (target 48, drawing 36, stroke 2.5, accessible names), divider, «network and clock» block (36 px icon, time 25/32) — one focusable element that opens the quick menu. Over a flat background both capsules are matte `#141416` with a 12 % edge. Selected tab: fill text 10 % plus a 1 px edge text 56 %; focused tab: inversion.
- Home: hero art of the focused item, 700 px, one dim; title 57/66; no buttons. First shelf «Продолжить просмотр», start focus on its first card. 16:9 shelf 4×410 (card 410×231, radius 24), posters 6×260, gap 40, progress bar 6 px; the next shelf shows its edge. No permanent hint line, no mark.
- Focus: K14–K18 — gap 3 px `#08080A` + ring 3 px `#F4F4F5` (×2 at 4K), shadow `0 20 50` black 55 %; scales poster 1.10, 16:9 card 1.08, key 1.06, button 1.05, tile 1.03, row 1.02; spring 300 ms / 0.8 in, 200 ms out; press ×0.97 in 100 ms; edge bump 6 px / 200 ms without sound; auto-repeat 400 ms then 120 ms, no scale animation while repeating; ring appears in 100 ms (instantly while repeating). Idle 8 s: images of unfocused shelf cards dim to 80 %, text never dims.
- Navigation: geometric moves; each shelf remembers its item; Up from the first shelf goes to the current tab; Back: start of shelf → tabs → exit; no traps. Button hints only on the on-screen keyboard, in dialogs and on first run.
- Quick menu: panel 560×960 on the right, offsets 80 / 60, radius 32, padding 32, thick on `scrim.modal`; top chrome under the scrim is solid. Top to bottom with 16 px gaps: clock 57/66 and date (98); server row with a lamp or the mini player (88, matte row, text 8 % fill); volume (88); four tiles 240×136, radius 24, gap 16, fill text 8 % (288); «Сон» 96 with «Гаснет только экран», start focus; «Перезагрузить» and «Выключить» capsules 66; «Открыть рабочий стол» capsule 66. Total 886 of 896 px. While an update waits, «Перезагрузить» becomes «Перезагрузить и обновить». Enters from the right, 32 px, 300 ms emphasized; leaves in 200 ms; no blur or scale of the background.
- Opening the quick menu: Home held 0.8 s; menu or centre gamepad button; the «network and clock» block with OK; a «quick menu» icon last on the player bar; a second CEC binding (Menu/Options or a colour key).
- Hold keys (OK 0.5 s, Home 0.8 s; configurable 0.35 / 0.5 / 0.8): the short action fires on release; if a remote sends release right after press or never, the short action fires after 80 ms and holds are treated as unavailable for that device.
- Device settings: left (x 80–720) icon 160, title 48/56, hint 29/40 up to 640 px; right (x 880–1840) list 960, row 104, radius 24, gap 8, icon 48, title 31/38, hint 25/32 (up to 30 characters), value on the right. Order: Сеть, Экран, Звук, Пульты и геймпады, Обновления, Хранилище, Питание и запуск, Специальные возможности, Профили и учётная запись, Язык и регион, О системе.
- Power: «Сон» blanks the screen and puts the TV on standby over CEC; restart and shutdown ask only when someone is watching or a recording runs, the dialog names the devices, focus on «Отмена». Power button — «Сон»; held 3 s — the power menu. Wake ≤ 2 s to the same place, no sound.
- Idle: screensaver after 5 minutes (clock 76/84 on `#08080A`, position changes once a minute); «Сон» after the «Сон при простое» setting (15 min / 30 min / 1 h / Never, default 30 min); the count does not run during playback.
- Player bar: clear with the lens over the player's own dim (≥ 25 % black), no flat highlight; falls back to thin when the dim is absent or the tier is lowered.
- On-screen keyboard: full-screen input; field 1040×96; keyboard 1600 px, matte; key 120×72, gap 8, radius 16, glyph 31/38 w500; ЙЦУКЕН / QWERTY / українська; Latin first for passwords and addresses; rows wrap; the last password character is visible for 1.5 s. Gamepad: left face button — erase, top — space, left bumper — case, right bumper — language, menu button — done, right face button — cancel, triggers — cursor.
- Notifications: one at a time, top right, 520 px, padding 24, radius 32, regular; queue up to 5; 8 s (24 s with the screen reader); no buttons, never take focus; title 29, text 25; not shown over a menu or dialog; each stays in the quick-menu list.
- Text size 115 / 130 / 150 %: text and the height of its rows, tiles and buttons grow; art, the safe area, the quick-menu width and the keyboard grid do not. Settings row 104 / 120 / 136 / 156 px. From 130 % quick-menu tiles become rows and the power row stacks. Default by EDID diagonal: ≥ 55″ 100 %, 43–54″ 115 %, < 43″ 130 %, unknown 115 %.
- Glass tiers and auto-downgrade: on first run a 2 s test scene with shader warm-up (p95 raster > 12 ms → matte); at run time — p95 > 12 ms over a 120-frame window in two windows within 60 s, counting only raster time of frames with a blurred surface on screen, skipping the first 2 s after a screen change. One step down, no return until the session restarts, logged. Until the shader has the cap uniform: temporary veils — tab capsule 68 %, notification 76 %, player bar ≥ 68 % under text.
- Sound and haptics: per P-9 — interface sounds on, startup sound off; silence during media, passthrough, volume 0, «Не беспокоить», wake and post-update restart; gamepad rumble for list edge (30 ms, 25 %), hold fired (40 ms, 40 %), error (2×30 ms, 35 %).

### Budget on an N100 (acceptance, measured on hardware)

To home ≤ 25 s; first session frame ≤ 3 s; input response ≤ 50 ms; frame p95 ≤ 12 ms and p99 ≤ 16 ms (shelf scroll, 20 focus steps, quick menu, forward and back); idle ≤ 2 % CPU; UI memory ≤ 450 MB; trailer autoplay off.

Other acceptance: the six-key rule (network, sound, update, power, accessibility reachable with arrows, OK and Back); mandatory screenshots of the top row and quick menu in ru and uk at 150 %; the DIST-029 and DIST-031 done-when lines; the seven accessibility gates per screen recorded in `docs/checks/`.

Changes DIST-029, DIST-030, DIST-031: replace «Kinolune-сессия» / «ТВ-режим» wording with «Режим ТВ», add `kinolune-shelld`, the quick menu and the notification rules; DIST-031's settings list becomes the order above.

---

## WP-7. Graphical installer

Blocked by В7 (primary face, before or after release) and В8 (default language; the code defaults to Ukrainian today, the council recommends Russian).

Files: `distro/installer/cmd/alpha-installer` (serve a web page), new `distro/installer/internal/webui/` with `static/`, `distro/installer/internal/{answers,install,disks}` (unchanged engine: `answers.Answers`, `Validate`, `progress.jsonl`), `distro/installer/live/usr/lib/systemd/system/` (kiosk unit: cage + cog), `distro/installer/Containerfile`.

- Graphical face when a KMS screen of at least 1024×768 exists; TUI on serial, `nomodeset`, SSH, or by key.
- Four steps: Language (no question, three rows; a focusable «Размер текста» row) · Disk (switch «Оставить место под медиатеку», on from 256 GB, 64 GB for the system, pool `media`) · Name and password · Review. Network: DHCP silently, static by a link on Review, Wi-Fi only without a cable. After install: UEFI boot order and a cancellable 10 s restart.
- Scale: root scale = (screen height / 1080) × k; k = 1.0 when the EDID diagonal is ≥ 32″, or the first input came from a remote or gamepad, or the diagonal is unknown; k = 0.7 when it is known and below 32″; `+` / `−` and the «Размер текста» row switch 0.7 / 0.85 / 1.0. Body text never below 14 physical px. Lines 1 physical px; focus ring and gap = max(2 physical px, 3 logical px × scale).
- Look on the logical canvas: background `#08080A`; column min(1040, width − 160) centred, text left; mark 48 px top left, «2 из 4» top right; title 57/66 w600; intro 29/40 `#96969C`; panels `#141416`, radius 24, rows 104 (fields 88), seam 12 %; focus = inversion and ring, no scale, no spring; selected row = 16 % and a 32 px check; floating action capsule: buttons 66 with 8 px padding, 80 px from the bottom, `glass.chrome`; dialog 880 px, radius 32, padding 32, `glass.chrome-dense` on `scrim.modal`; step change 400 / 300 ms with a 24 px shift. Progress and «Готово» repeat the «mark and line» frame on `#08080A`. Dark only. On llvmpipe glass is solid `#1F1F21`.
- Erase: dialog «Стереть диск {имя}?», focus on «Отмена», button «Стереть и установить».
- Voice prompt once per install on the first screen after 20 s without input, in ru, en, uk in turn: «Нажмите ОК или Enter, чтобы включить озвучивание экрана»; while its window is open OK / Enter only turns the screen reader on; the three lines are visible under the language list (space reserved). Without a working screen reader the installer points to the TUI `--plain`.
- ARIA: `radiogroup`, `switch`, `alertdialog`, `progressbar` with `aria-valuetext`.
- The installer writes language and early-stage flags through `bootc kargs` and places the GRUB theme language variant.
- On-screen keyboard: the WP-6 spec, second implementation for the web.
- No separate post-install wizard; optional first-session screens (remote or gamepad, screen edges, text size, network, QR for a phone, library folders) live in the app, same column and focus.

Acceptance: `distro/tests/vm-install.sh` passes through the graphical face; screenshots at 1024×768, 1280×720, 1366×768, 1920×1080, 3840×2160 in ru / en / uk; a full install with a keyboard only and with a remote only.

---

## WP-8. App alignment

Files: `design/flutter/pa_design/`, `clients/flutter/app/lib/theme/`, generated tokens for Apple and Android.

- Take the WP-1 token changes (solid fallback, scrim, TV display 76/84, backdrop cap). Check Flutter goldens in both flavours.
- Light accent `#1A1A1B` in the apps only with В17.
- The tvOS app keeps `focus.specular-opacity` and `focus.tilt-max`.
- The DSN-047 player bar is the reference for the TV-mode player bar; only the cap and the «quick menu» icon are added in TV mode.

---

## WP-9. ADR, documents, mockups into the repository (DSN-022)

- `docs/adr/NNNN-kinolune-os-apple-style-direction.md` from `docs/design/os-v3/ADR-draft.md`; next free number (0258 at the time of writing — check, other branches may take it); update `docs/adr/README.md`.
- `docs/design/kinolune-os-design.md` (new) — the normative spec, from proposal v5 sections P-1…P-22.
- `docs/design/distro-ui-bar.md` and `docs/design/admin-v2.md` — rewrite the web-admin layout lines (В1); replace «Big Picture» with «Режим ТВ».
- `design/os/` (new) — mockup sources and PNGs from `mockups/`. DSN-022's done-when asks for light and dark mockups of every screen; the council delivers dark for everything and light for one web page, and proposes to narrow that line: light exists only for the desktop and the web admin, and ships after the В3 gate.
- `docs/STRATEGY.md` / `docs/STATUS.md` — one line each.
- Tick DSN-022 in `docs/ROADMAP.md` once the owner accepts the ADR.

---

## Proposed new task files

IDs are placeholders: take the next free number in each series when creating the file. Text is in the repository's task language and format.

### `docs/tasks/DIST/DIST-0NN.md` — служба сеанса

```markdown
- [ ] **DIST-0NN** `kinolune-shelld`: служба сеанса и возврат в режим ТВ
  - Что: пользовательская служба (Go, MPL-2.0, D-Bus, polkit) — посредник режима ТВ и рабочего стола к NetworkManager, PipeWire, BlueZ, libcec, logind и `alpha-updated`. Ловит удержание «Домой» 0,8 с на пульте, удержание центральной кнопки геймпада 0,8 с и `Super+Esc` в сеансе рабочего стола и открывает экран завершения с фокусом на «Режим ТВ». Проверяет «кто-то смотрит / идёт запись» перед перезагрузкой и выключением. `kinolune-session-select` пишет настройки менеджера входа и переключает сеанс. Одно хранилище доступности `/etc/kinolune/accessibility.conf` и его применение к KDE, GSettings и порталу.
  - deps: DIST-028 · size: L · parallel: yes · веха: M12 · ref: ADR «Kinolune OS: направление дизайна», DIST-029, DIST-030
  - done when: на тестовом ПК возврат в режим ТВ работает с пульта и с геймпада без клавиатуры; переключение сеансов в обе стороны ≤ 10 с; перезагрузка при идущем просмотре показывает диалог с устройствами и фокусом на «Отмена»; настройка «Меньше движения» из режима ТВ применяется на рабочем столе после входа.
```

### `docs/tasks/DIST/DIST-0NN.md` — графический установщик

```markdown
- [ ] **DIST-0NN** Графический установщик: веб-страница в киоске
  - Что: второе лицо того же движка установки (`answers.Answers`, `Validate`, `progress.jsonl`) — страница `alpha-installer` в киоске cage + cog при экране от 1024×768; TUI остаётся для serial, SSH и `nomodeset`. Четыре шага: язык, диск, имя и пароль, проверка. Плотность «диван», фон `#08080A`, фокус — инверсия и кольцо, управление клавиатурой, пультом и геймпадом, масштаб по диагонали из EDID, голосовая подсказка для включения озвучивания экрана, экранная клавиатура. Значения — в спецификации дизайна ОС.
  - deps: DIST-006, DIST-007, DSN-022 · size: L · parallel: yes · веха: M10 · ref: ADR «Kinolune OS: направление дизайна»
  - done when: `vm-install.sh` проходит через графическое лицо; установка от начала до конца только с клавиатуры и только с пульта; снимки на 1024×768, 1280×720, 1920×1080 и 3840×2160 на ru, en, uk записаны в `docs/checks/`; без рабочего экранного диктора установщик направляет в TUI `--plain`.
```

### `docs/tasks/DIST/DIST-0NN.md` — TUI восстановления

```markdown
- [ ] **DIST-0NN** Восстановление: TUI вместо оболочки dracut
  - Что: при сбое загрузки, который не лечит автооткат, вместо оболочки dracut запускается TUI в режиме восстановления: причина в одну-две фразы, до трёх действий с безопасным по умолчанию, код = ключ строки и адрес `kinolune.com/help/<ключ>`, `L` — журнал, `T` — терминал. Автодействие: отсчёт 30 с, любая клавиша останавливает его насовсем, только безопасное действие, один раз. В режиме `--plain` и при озвучивании экрана отсчёта нет.
  - deps: DIST-039, DIST-011 · size: M · parallel: yes · веха: M10 · ref: ADR «Kinolune OS: направление дизайна»
  - done when: в QEMU образ с испорченным разделом данных показывает экран восстановления, загрузка прошлой версии срабатывает сама через 30 с и не срабатывает после нажатия клавиши; снимок терминала 80×24 в тестах; после второй неудачи экран ждёт человека.
```

### `docs/tasks/DSN/DSN-0NN.md` — ворота контраста для стекла

```markdown
- [ ] **DSN-0NN** Ворота контраста для стекла и состояний
  - Что: `validate-tokens.mjs` считает составные пары: подложка, потолок яркости, вуаль стекла, блик, заливка состояния. В `contrast.pairs.json` добавляются пары стекла над худшей подложкой, статусы на стекле и на выделенной строке, края элементов управления, светлое стекло. Числа совета воспроизводятся до второго знака.
  - deps: DSN-002 · size: S · parallel: yes · веха: M10 · ref: ADR «Kinolune OS: направление дизайна»
  - done when: `npm run check` в `design/` падает на намеренно испорченной паре; таблица пар из плана реализации проходит; пары светлого стекла под заливкой состояния посчитаны.
```

### `docs/tasks/TV/TV-0NN.md` — системные слои режима ТВ в приложении

```markdown
- [ ] **TV-0NN** Режим ТВ: быстрое меню, уведомления, диалоги, экранная клавиатура
  - Что: слои внутри приложения Kinolune в режиме ТВ: быстрое меню 560×960 (часы, сервер или мини-плеер, громкость, четыре плитки, «Сон», «Перезагрузить», «Выключить», «Открыть рабочий стол»), уведомления без кнопок, диалоги на стекле thick, экранная клавиатура 120×72 с раскладками ЙЦУКЕН, QWERTY, українська. Параметр потолка яркости в `liquid_glass.frag`. Автопонижение ступени стекла по времени кадра. Перестройка при размере текста 115 / 130 / 150 %.
  - deps: TV-005, DSN-022 · size: L · parallel: yes · веха: M12 · ref: ADR «Kinolune OS: направление дизайна», ADR-0257
  - done when: быстрое меню при 100 % помещается без прокрутки (886 из 896 px); снимки верхнего ряда и быстрого меню на ru и uk при 150 % записаны; на N100 кадр p95 ≤ 12 мс на прокрутке ряда и открытии быстрого меню; экранная клавиатура проходится пультом и геймпадом.
```

### `docs/tasks/DIST/DIST-0NN.md` — озвучивание фокуса (запасной путь)

```markdown
- [ ] **DIST-0NN** Озвучивание экрана в режиме ТВ без Orca [может быть]
  - Что: если эксперимент покажет, что Orca не читает Flutter в сеансе режима ТВ, приложение само озвучивает фокус через speech-dispatcher в порядке «название — роль — состояние — место — подсказка». speech-dispatcher и eSpeak NG — отдельные системные пакеты, в клиент не линкуются.
  - deps: DIST-029 · size: M · parallel: yes · веха: M12 · ref: ADR «Kinolune OS: направление дизайна», эксперимент (а)
  - done when: с завязанными глазами на тестовом ПК включается озвучивание, открывается быстрое меню, меняется громкость и выполняется «Сон»; запись в `docs/checks/`.
```

## What the mockups do not prove

The mockups are browser renders. Refraction on the tab capsule and player bar is approximated in CSS; JetBrains Mono stands in for Terminus on GRUB and TUI frames; the light web page uses estimated light surface values (`#F3F3F7`, `#FDFDFF`, `#ECECF0`) that the token generator must replace; KDE frames show our own surfaces and an idealised stage-2 window, not real Breeze metrics. Treat the numbers in this plan and in proposal v5 as normative and the pictures as illustration.
