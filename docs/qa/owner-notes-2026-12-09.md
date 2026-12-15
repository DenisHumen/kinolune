<!-- SPDX-License-Identifier: MPL-2.0 -->

# Замечания владельца по редизайну v2, 2026-12-09

Получены после релиза app 0.1.0-alpha.27. Задачи — DSN-032…DSN-040 в ROADMAP.


## 1. «Новое в медиатеке» — rich banner
Now: small text notice (lib/notices/notice_feeds.dart:247, noticeNewInLibrary) with titles list + «Закрыть».
Want: pops up immediately as a small banner with the media's backdrop/banner image, title, short description, ratings by services (TMDB/IMDb/Shikimori/AniList…), episode count. Several new items → carousel/stack, tap → media page.

## 2. Home «Продолжить просмотр» — Twitch VOD card unreadable
Now: card shows only «Запись Twitch», empty dark frame (no thumbnail), duplicated remaining time («ещё 4 ч 46 мин» badge + «осталось 4 ч 46 мин» caption), no title.
Want: VOD thumbnail as background; channel small round avatar + channel name; stream title (caption line); maybe game/category, stream date, duration. Remove duplicate remaining-time. Same layout as other Continue cards (title + subtitle under the card).

## 3. Update banner «Kinolune обновлён до версии …» — glass looks cheap + black empty edges
Now: full-width glass bar; glass reads flat/cheap (muddy brown tint, weak edge/highlight, no depth); black empty strip visible around/at the edges (bar inset with black frame, rounded corners clip over black instead of over content/backdrop — probably blur source is black or container margins show an opaque layer behind).
Want: premium liquid glass (real backdrop blur of the content beneath, light top highlight, subtle 1px rim, soft shadow, saturation boost), no black frame at edges — banner floats over content. Applies to the shared glass (PaGlass) overall — review glass recipe app-wide.

## 4. Update banner «Что нового» — expands abruptly
Want: smooth animated expand/collapse (height + fade, PaMotion, instant under reduce motion).
Also seen on the screenshot (my additions): notes shown as raw markdown text («- » bullets, «. .» artefact at the end, version title repeated twice); long list without scroll/max height. Render markdown (bullets, headings), cap height with scroll, show only the user's language section (ru/uk/en) not «What's new (EN)» too.

## 5. Desktop/tablet sidebar — not Apple-like, too big
Now: wide glass panel with large row height (~44px), big gaps, big logo, selected pill wide.
Want: compact like macOS/iPadOS sidebar (Apple TV app, Music, Finder): row ~28–32 px, SF-like 13–14 pt text, small icons tinted by accent, tight vertical rhythm, section headers small caps grey («Медиатека», «Стримы»…), selection = rounded subtle fill hugging the row, panel narrower (~200–220 px), logo smaller; optional collapse to icons. Keep TV focus version large (TV stays as is).

## 6. Palette — owner dislikes №12 «Бордо и графит» overall
Want: try grey-black-silver (graphite/black base, silver/neutral accents, no burgundy tint in surfaces/glass/sidebar/buttons). Palette is one file (design/tokens/palettes) → make a new palette (e.g. «Графит и серебро»), generate, show side-by-side screenshots vs №12 on Home/detail/settings, owner picks. Primary button: silver/white-on-graphite instead of pink-burgundy.
Also seen on this screenshot (my additions):
- Home hero art does not span the full width: boxed image with dark bands left/right and hard edges; should bleed edge-to-edge under the sidebar and fade into the page.
- «Продолжить просмотр» cards: thumbnail split into a sharp part and a blurred part (2nd–4th cards: left strip sharp, rest blurred) — looks broken (UI-037 sharp/blurred composition misapplied for 16:9 thumbs? or poster used instead of still).
- Badge «Серия/Фильм» + «ещё N мин» on image AND «осталось N мин» under the card — duplicated remaining time (same as note 2).
- Title line «Некий Теневой Item» — suspicious title (recognition/localization issue) — check.

## 7. Hover preview window (3 s glass popup on desktop) — add screenshots strip
Want: in the popup, a row of stills from the media: up to 6, 3 visible at a time, auto-advance every 2 s (smooth slide, loop), pause on hover over the strip, static under reduce motion. Sources by priority: TMDB backdrops/episode stills (already cached metadata), else frames from local trickplay/keyframes (pa-trickplay) spread across the runtime (skip first/last 10% to avoid logos/credits), else hide the strip. Lazy-load, small thumbnails, no network on metered.

## 8. Detail page (show/movie) — action buttons are a mess
Owner: fact chips (year, seasons, episodes, genres, quality, TMDB rating) are good — keep. Buttons: too many in two uneven rows (Смотреть, Трейлер, Порядок TMDB, Скачать сезон, Ещё, Исправить распознавание, Удалить). Do not remove features — group them properly.
Plan (Apple TV app style): one row: primary «Смотреть C1·Э1» (or «Продолжить») + «Трейлер» + round icon buttons «В избранное»/«Просмотрено» + «•••» menu. The «•••» is the UI-063 glass menu with sections: «Серии» (Порядок TMDB/абсолютный, Скачать сезон), «Медиатека» (Исправить распознавание, Отметить просмотренным), destructive «Удалить» last in red. Same order on movie, show, season pages; TV: same row, menu opens as glass sheet. Remove the separate «Ещё» text button (description «Ещё» stays).

## 9. Season tabs — liquid «bubble» transition
Want: when switching seasons the selected glass pill behaves like a liquid bubble: it stretches toward the new tab (leading edge moves first, trailing edge follows — gooey/metaball), walls «pop» and the bubble flows into the neighbouring season, then settles with a slight overshoot/wobble (spring). Like iOS 26 Liquid Glass segmented control. Implementation idea: one shared indicator painted by CustomPainter with two animated edges (different spring curves) + slight vertical squash in the middle of travel; jumps over several tabs stretch more. Reduce motion → plain cross-fade. Reuse for all v2 segmented controls/tab pills (filters, settings tabs, Twitch tabs).

## 10. Home hero (and detail backdrop) — art narrower than the screen, empty sides (esp. ultrawide 21:9/32:9)
Want: when the backdrop is narrower than the viewport, extend it so it feels full-width: sample edge colours of the image (left/right columns + dominant palette) and paint soft gradients/blurred extension that continue the image to both sides; image edges feathered into the extension (no hard edges). Works at any aspect ratio incl. ultrawide; also for the detail page backdrop and TV.
Approach: (a) cheap and always: edge-colour extension — per-row average of the outermost ~8% columns, stretched + heavy blur, mixed into palette-derived ambient gradient; feather mask on the image sides; (b) better when available: pick a wider image (TMDB backdrop 16:9 / original size, or fanart.tv) — choose the backdrop with aspect closest to the viewport; (c) optional mirrored+blurred copy. Compute colours once per image (isolate) and cache.
Combine with note 6 (hero should bleed edge-to-edge under the sidebar).
