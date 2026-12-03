<!-- SPDX-License-Identifier: MPL-2.0 -->

# illustrations

Иллюстрации пустых состояний, ошибок и онбординга. Предпочтительно SVG; растр — только если без него нельзя (тогда через Git LFS). Только собственная работа или свободная лицензия с записью в `../LICENSES.md`.

Пустые состояния в стиле знака v2 (DSN-016) генерируются кодом: исходник — [`../brand/v2/src/empty-states.mjs`](../brand/v2/src/empty-states.mjs), готовые SVG для тёмного и светлого интерфейса — [`../brand/export/empty-states/`](../brand/export/empty-states/) (`npm run brand:v2:export -- glass-crescent`). Холст 512×384, прозрачный фон, без текста: заголовок и подсказку рисует приложение.

![Пустые состояния: медиатека, источники, поиск, «Буду смотреть», нет связи, музыка](../brand/export/empty-states/preview.png)
