<!-- SPDX-License-Identifier: MPL-2.0 -->
# alpha-admin front-end rewrite: implementation spec (DIST-040)

Scope: `distro/admin/internal/webui/static/` (app.css, index.html, js/*.js, i18n/*.json). `tokens.css` is generated, so don't edit it. Go changes are limited to the list in §9. The API stays the same.
Inputs merged: seven reviews (proxmox-ia, visual-craft, glass-motion, a11y, copy-i18n, responsive, bugs-states), screenshots in `.shots/before/`, `docs/design/distro-ui-bar.md` and `docs/tasks/DIST/DIST-040.md`.

---

## 1. Direction

1. **Product:** the console of one home media server. Its job is to answer "is anything wrong, and where?" in two seconds, then let you fix it on the object itself.
2. **Character:** a calm, dense instrument panel, like a rack at night. The UI is monochrome silver on near-black, and colour appears only when something has a status.
3. **World:** a Proxmox VE structure built from the objects the API already returns: node → storage pools / drives / shares / services / network interfaces. Each object gets an object header, text tabs and even tables, with a task log at the bottom.
4. **Signature detail:** the status lamp. It is one solid dot (8 px, no glow) used the same way in the tree, the object header, tables and the task log. The worst status rolls up the tree to the node and into the header pill.
5. **Glass lives only on the floating layer:** the header (content scrolls under it), dialogs, toasts and menus. The tree, panels, tables, the task log and the login card are matte.

---

## 2. Design tokens (top of app.css, after tokens.css; replace the current `:root` block)

```css
:root {
  /* Surfaces: four visible steps, one hue */
  --floor:   var(--pa-bg-base);          /* #08080a page */
  --rail:    color-mix(in oklab, var(--pa-bg-base) 50%, var(--pa-bg-elevated)); /* ≈#0e0e10 tree */
  --shelf:   var(--pa-bg-elevated);      /* #141416 panels, task log, login card */
  --tray:    var(--pa-bg-elevated-2);    /* #1f1f21 panel title strip, table head, matte menus */
  --well:    var(--pa-bg-sunken);        /* #040406 inputs, journal, meter track (sunken only) */
  --hover:   color-mix(in oklab, var(--pa-text-primary) 5%, transparent);
  --picked:  color-mix(in oklab, var(--pa-text-primary) 8%, transparent);

  /* Ink */
  --ink:   var(--pa-text-primary);       /* #f4f4f5 */
  --ink-2: var(--pa-text-secondary);     /* #96969c */
  --ink-3: var(--pa-text-tertiary);      /* #8f8f95 (replaces the failing #66666b) */

  /* Lines */
  --seam:        color-mix(in oklab, var(--pa-text-primary) 8%, transparent);   /* dividers */
  --seam-strong: color-mix(in oklab, var(--pa-text-primary) 14%, transparent);  /* panel outline, table head bottom */
  --ctl-edge:    #6b6b70;  /* input/select border, switch-off track, meter outline: 3.47:1 on shelf, 3.86:1 on well */

  /* Accent and status (status only) */
  --accent: var(--pa-accent-default); --accent-ink: var(--pa-text-on-accent);
  --led-ok: var(--pa-status-success); --led-warn: var(--pa-status-warning);
  --led-bad: var(--pa-status-danger); --led-off: #6b6b70;
  --focus: var(--pa-focus-ring);         /* #f4f4f5 */

  /* Type: Inter, 13 px base. Nothing smaller than 12 px for text. */
  --t-sm: 12px;  /* captions, axis, counts, table meta: line-height 16px */
  --t-md: 13px;  /* body, tables, tree: line-height 20px */
  --t-lg: 15px;  /* object header name, login brand: line-height 20px, weight 600 */
  --t-xl: 20px;  /* health headline only: line-height 28px, weight 500 */
  /* --t-xs and --t-2xl are removed. Weights: 400 body, 500 labels/tabs, 600 headings. No uppercase, no letter-spacing. */

  /* Space: 4 px grid */
  --s1: 4px; --s2: 8px; --s3: 12px; --s4: 16px; --s5: 20px; --s6: 24px; --s8: 32px; --s10: 40px;

  /* Radii */
  --r-ctl: 6px; --r-panel: 8px; --r-float: 12px; /* header is square (docked edge-to-edge) */

  /* Sizes */
  --header: 48px; --tree: 264px; --objhead: 56px; --tabs: 36px;
  --row: 32px; --row-tree: 28px; --ctl: 30px;
  --dock: 32px; --dock-open: 200px;

  /* Focus ring: 2 px solid #f4f4f5, offset 2 px (16.7:1 on shelf) */
  --ring: 0 0 0 2px var(--floor), 0 0 0 4px var(--focus);

  /* Motion: the shared Kinolune curves */
  --m-press: 100ms; --m-hover: 120ms; --m-pop: 180ms; --m-panel: 240ms; --m-out: 140ms;
  --ease-out: var(--pa-motion-curve-standard);    /* cubic-bezier(0.2,0.8,0.2,1) */
  --ease-in:  var(--pa-motion-curve-accelerate);

  /* Glass: the regular variant tuned for near-black (if the palette generator owns these, add an onyx "admin-regular" role there later) */
  --glass-tint: rgb(20 20 22 / 0.62);
  --glass-tint-dense: rgb(20 20 22 / 0.78);   /* dialogs, menus, toasts */
  --glass-blur: 28px; --glass-sat: 1.2; --glass-bright: 1.06;
  --glass-matte: #161618;
  --glass-shadow: 0 1px 0 rgb(0 0 0 / .5), 0 12px 32px -12px rgb(0 0 0 / .7);
  color-scheme: dark;
}
@media (pointer: coarse) {
  :root { --ctl: 44px; --row: 44px; --row-tree: 44px; --dock: 44px; --tabs: 44px; }
}
```

Global rules:
- `:focus-visible { outline: 2px solid var(--focus); outline-offset: 2px; }` everywhere. Inputs use `border-color: var(--ink-2)` plus the outline. Delete the 3 px `--accent-soft` box-shadow ring (app.css:135).
- Mono (`--mono`, 12 px, letter-spacing 0) is only for machine identifiers: unit names, MACs, device paths, kernel, TLS fingerprint, journal and ports. Versions, IPs, user names and sizes use Inter with `font-variant-numeric: tabular-nums`.
- Icons: lucide, 16 px, stroke 1.5, `currentColor`, opacity 1. Chevrons in selects, links and the tree are the lucide `chevron-down` / `chevron-right` (SVG data URI for select, below). Delete the gradient-triangle select arrow (app.css:457) and the typed `›` `::after` links (app.css:407).
- `select { background-color: var(--well); background-image: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='16' height='16' fill='none' stroke='%2396969c' stroke-width='1.5' stroke-linecap='round' stroke-linejoin='round'%3E%3Cpath d='m4 6 4 4 4-4'/%3E%3C/svg%3E"); background-repeat: no-repeat; background-position: right 8px center; background-size: 16px; padding-right: 28px; }`. Never use the `background:` shorthand on a select.
- Lamps: `.dot { width: 8px; height: 8px; border-radius: 50%; box-shadow: inset 0 0 0 1px rgb(0 0 0 / .35); }`, with `.dot.ok|warn|bad|off|unknown`. `unknown` uses `--led-off` with a 1 px `--ink-3` ring. Delete every glow (app.css:226-228, 257-259, 265-267, 340-341). Running tasks use a 12 px spinner (1.5 px `--ink-2` ring, 800 ms linear), never `warn`.
- Buttons: height `--ctl`, radius `--r-ctl`, 1 px `--seam-strong` border, `--shelf` fill. `.primary` = `--accent` fill + `--accent-ink`. `.danger` = `--led-bad` text + `--seam-strong` border (never a red fill). `.ghost` = no border. `.small` = 26 px (36 px on coarse pointers). Press: `transform: scale(.98)` on bordered buttons only, never on `.ghost` or `td.actions` buttons. `button[aria-busy=true]` swaps its icon for the spinner and is `disabled`.
- Switch: track 32×18, off = `--ctl-edge` fill, on = `--accent` fill with a `--floor` thumb. Coarse pointers: 44×26 with a 22 px thumb.
- Meter: 6 px high, `--well` track with a 1 px `--ctl-edge` inset, fill `--ink-2`; at ≥85 % the fill is `--led-warn`, at ≥95 % `--led-bad`. `role=meter` with `aria-label` and `aria-valuetext`.
- Skeleton: a static `--shelf` block with opacity .6→1 over 1.2 s ease-in-out, alternating. It only appears after 150 ms (`animation: fade 1ms 150ms both`) and has no animation under reduced motion. Rename `.skeleton.head` to `.skeleton.title` (it clashes with `.head`).

---

## 3. Shell

### 3.1 Layout grid (desktop ≥1024 px)

```
┌──────────────────────────── header 48 (glass, fixed, full width) ───────────────────────────┐
│ ◐ Kinolune OS │ kinolune › Storage › media                 [● 2 warnings] [⟳ 1] [anna ▾] │
├──────── tree 264 (matte --rail) ────────┬──────────── main (scrolls under header) ─────────┤
│ ● kinolune                       2 ⚠    │ ┌ object header 56 ──────────────────────────────┐│
│ ▾ Storage                               │ │ ● media   RAID1 · 1.2 TB free of 3.6 TB  [Replace disk]││
│     ● media             1.2 TB          │ ├ tabs 36 ───────────────────────────────────────┤│
│   ▾ Drives                              │ │ Summary  Members                                ││
│     ● Samsung SSD 980   38 °C           │ └────────────────────────────────────────────────┘│
│     ● SanDisk Ultra     —               │   panels / tables (matte --shelf)                │
│     ● WDC WD40EFRX      35 °C           │                                                  │
│ ▸ Shares                       3        │                                                  │
│ ▸ Services                  1 failed    │                                                  │
│ ▸ Network                      2        │                                                  │
├─────────────────────────────────────────┴──────────────────────────────────────────────────┤
│ Tasks  ⟳ Install update 45.20261218.1 — 42 %                                         ⌃   │ dock 32 / 200 (matte)
└────────────────────────────────────────────────────────────────────────────────────────────┘
```

```css
.app { display: grid; height: 100dvh;
  grid-template: "tree main" 1fr "dock dock" auto / var(--tree) minmax(0,1fr); }
.head { position: fixed; inset: 0 0 auto 0; height: var(--header); z-index: 20;
  padding-top: env(safe-area-inset-top); display: grid;
  grid-template-columns: var(--tree) 1fr auto; align-items: center; }
.tree { grid-area: tree; overflow: auto; background: var(--rail);
  border-right: 1px solid var(--seam); padding: calc(var(--header) + var(--s2)) var(--s2) var(--s4); }
.main { grid-area: main; overflow: auto; min-width: 0;
  padding: calc(var(--header) + var(--s5)) var(--s6) var(--s8);
  scroll-padding-top: calc(var(--header) + var(--s4)); scroll-padding-bottom: var(--s6); }
.dock { grid-area: dock; }
```

- The header spans the full width and is docked: square corners, a bottom seam (`box-shadow: inset 0 -1px 0 var(--seam)`), no 8 px inset and no 14 px radius. The tree and main both scroll under it, so the glass has content behind it. Its column 1 is the tree width, so the crumbs start exactly on the main content's left edge.
- Build the shell **once** after login (header, tree, main, dock). On route change, update only `aria-current`, the crumbs, `document.title` and `main.replaceChildren(...)`. Never call `app.replaceChildren(skip, header, tree, main, dock)` per route (app.js:154).
- Remove `aria-live` from `#app` (index.html:27). Add `<div id="announce" class="sr-only" aria-live="polite">`, which gets `document.title` after each navigation.

### 3.2 Header (glass, 48 px)

Left to right:
1. Brand (in the tree column): 20 px mark + "Kinolune OS" at `--t-md`/600. It links to `#/node`.
2. Breadcrumbs: they follow the selected object, e.g. `kinolune › Storage › media › Members`. The separator is the lucide chevron-right at 12 px in `--ink-3`, and the last crumb is `--ink`. No "Cluster" crumb: it appears only when DIST-041 adds a second node.
3. Status pill: a worst-status dot + text. Text is "All good" / "2 warnings" / "1 problem" (ru/uk below). It is a 28 px ghost button that opens `#/node` with the notices panel focused. Unknown sources show "Status unknown" with the `unknown` dot.
4. Running tasks: shown only when >0. Spinner + number, `aria-label` = t('task.running_n'). Clicking opens the dock.
5. User menu (`<details>`, glass dense): login name + chevron. Items: "Reduce transparency" switch, "Language" (ru/en/uk radio), "API reference" (`/api/v1/openapi.yaml`), separator, "Sign out". Escape closes it and focuses the summary, and so does a pointerdown outside or a route change. No `aria-label` on the summary: the visible name plus sr-only "account menu".

### 3.3 Resource tree

Data: one shared store in app.js (`store.js` is allowed) polls every 10 s, guarded by visibility (`document.hidden` → pause). It loads `/system`, `/notices`, `/services`, `/disks`, `/storage`, `/network`, `/network/connections`, `/sharing` (feature-gated), `/system/update` and `/users` (feature-gated). Each source keeps `{data, error, at}`. Pages subscribe and do not refetch what the store has, and mutations call `store.refresh(keys)`.

Nodes (route in brackets):

| Level | Node | Right-aligned meta (`--t-sm`, `--ink-3`, tabular) | Dot |
|---|---|---|---|
| 0 | **hostname** [`#/node`] | problem count if >0 | worst of everything |
| 1 | Storage [`#/storage`] | pool count | worst of pools + drives |
| 2 | one per `storage.pools[]` [`#/storage/pool/<name>`] | free (e.g. `1.2 TB`) | `health.state` |
| 2 | Drives [`#/storage/drives`] | drive count | worst drive |
| 3 | one per `disks.drives[]` [`#/storage/drive/<device>`] (label = model) | temperature or `—` | `health.status` |
| 1 | Shares [`#/shares`] (feature `sharing`) | count | ok / off when SMB is not active |
| 2 | Media, Users, TimeMachine [`#/shares/<name>`] (localized labels) | "guest" marker for Media when guest read is on | — |
| 1 | Services [`#/services`] | "1 failed" in `--led-bad` text, otherwise count | bad if any failed |
| 2 | one per `services[]` [`#/services/<unit>`] (localized title) | — | active→ok, failed→bad, activating→warn, inactive→off |
| 1 | Network [`#/network`] | interface count | ok if connectivity full, warn limited, bad none |
| 2 | one per non-loopback device [`#/network/<iface>`] (label = interface) | first IPv4 or `—` | activated→ok, else off |

Node tabs (on `#/node/<tab>`): **Summary · Updates · Users · Access**. Updates gets a warn dot in the tab label when `available != null`.

Rendering:
- Semantics: `<nav aria-label="Resources"><ul role="tree">` with `role="treeitem"`, `aria-level`, `aria-expanded` on groups and `aria-current="page"` on the selected item. Roving tabindex: only one item has `tabindex=0`. Keys: Up/Down move, Right expands or moves to the first child, Left collapses or moves to the parent, Home/End, Enter/Space activates, and typing a character jumps to the next match.
- Rows: 28 px (`--row-tree`) with a 16 px column per level. Each row is `[chevron 16][dot-box 16][label][meta]` and the dot-box centres the 8 px dot. Indent per level is 16 px, so a level-2 label lines up under the level-1 label. Group chevrons rotate 90° over `--m-hover`.
- Selected: `background: var(--picked)`, `--ink` text, plus a 2 px `--ink` bar inside the row (`::before { left: 2px; top: 7px; bottom: 7px; border-radius: 1px }`). Hover: `--hover`, with background and colour transitions of `--m-hover --ease-out`.
- Expanded state persists in `localStorage['tree.open']`. Defaults: Storage and Drives open, others closed. A group that contains a bad item opens automatically.
- Old hashes redirect: `#/dashboard→#/node`, `#/updates→#/node/updates`, `#/users→#/node/users`, `#/advanced→#/node/access`, `#/disks→#/storage`, `#/system→#/services`, `#/sharing→#/shares`, `#/network→#/network`. Keep every existing `data-testid` whose element survives (e2e: `upd-state` with `data-state` is used by `distro/admin/tests/ui_update_rollback.py`), and update `nav-*` test ids to `tree-<route>`.

### 3.4 Object header and tabs

- The object header (56 px, on `--floor`, bottom seam) shows a dot, the name at `--t-lg`/600, a key fact in `--ink-2` `--t-md` (e.g. "RAID1 · 1.2 TB free of 3.6 TB"), and the actions right-aligned (max 2 visible, the rest in a "More" menu). The H1 is the object name, with `tabindex=-1` so it can be focused after navigation started from the tree.
- The tab strip is 36 px, `role="tablist"`, with text tabs only. Inactive tabs are `--ink-2` 500; the active tab is `--ink` with a 2 px `--ink` underline flush with the strip's bottom seam. No pills, no icons, 24 px gap between tabs. Left/Right arrows move between tabs (automatic activation), and each tab is a link to its own hash. A group or object with one view shows no tab strip.
- Below the tabs is the content: panels are `margin-top: var(--s4)`, `gap: var(--s4)`, max content width none (dense, full width).

### 3.5 Panels and tables (matte)

```css
.panel { background: var(--shelf); border: 1px solid var(--seam); border-radius: var(--r-panel); overflow: hidden; }
.panel > header { height: 36px; display: flex; align-items: center; gap: var(--s2); padding: 0 var(--s4);
  background: var(--tray); font: 600 var(--t-md)/20px var(--font); color: var(--ink); }
.panel > header .spacer { flex: 1 } /* right side: chip, small buttons, "All →" link */
.panel > .body { padding: var(--s3) var(--s4) var(--s4); }
.panel > table.table { width: 100%; } /* full-bleed: the table is a direct child, no body padding */
.table { border-collapse: collapse; font-size: var(--t-md); font-variant-numeric: tabular-nums; }
.table th { height: 32px; padding: 0 var(--s3); text-align: left; font-weight: 500; color: var(--ink-2);
  background: var(--tray); border-bottom: 1px solid var(--seam-strong); white-space: nowrap; }
.table td { height: var(--row); padding: 0 var(--s3); border-bottom: 1px solid var(--seam); white-space: nowrap; }
.table tr:last-child td { border-bottom: 0; }
.table th:first-child, .table td:first-child { padding-left: var(--s4); }
.table th:last-child, .table td:last-child { padding-right: var(--s4); }
.table .num { text-align: right; }
.table td.actions { width: 1%; text-align: right; }
.table tr[data-href] { cursor: pointer; } .table tr[data-href]:hover td { background: var(--hover); }
.tag { height: 18px; line-height: 16px; padding: 0 6px; border: 1px solid var(--seam-strong); border-radius: 4px; font-size: var(--t-sm); color: var(--ink-2); }
```

- Panel titles are `<h2>` (the page H1 is the object name). Hierarchy: h1 → h2 panel → h3 sub-section. Fix the h1→h3 skip at pages.js:12-13.
- Row actions: one 28×28 ghost icon button (lucide `more-horizontal`) per row opens a menu with contextual `aria-label`s (`t('users.actions_for',{name})`). The exception is when a row has exactly one non-destructive action (Connect/Disconnect, Mount/Unmount): that shows inline as `button.small` with a fixed `min-width: 96px`.
- Clickable rows (they navigate to an object) carry `data-href`, and the first cell holds a real `<a>` to the object, so keyboard users Tab to the link. Never put `tabindex` on a `<tr>`. Non-interactive rows get no hover.
- Phone tables follow §5.
- A key/value sheet `.kv` is a two-column grid, `grid-template-columns: 160px 1fr`, rows 24 px, labels `--ink-2`, values `--ink`. The same 160 px column is used everywhere.
- Text-only sections (no data) are not panels: they become a `.caption` (`--t-sm`, `--ink-2`, max-width 72ch) under the panel they explain.
- `.alert`: `background: color-mix(in oklab, var(--led-warn) 8%, var(--shelf))` (bad: `--led-bad`), no border, radius `--r-ctl`, padding 8 px 12 px, with an 8 px dot in place of the 3 px bar.

### 3.6 Task log dock (matte, grid row)

- The dock is a grid row under both columns: `background: var(--shelf); border-top: 1px solid var(--seam-strong)`. It does not float and has no glass. Collapsed it is 32 px (44 px on coarse pointers); open it is 200 px, resizable by dragging the top edge (min 120 px, max 50vh, persisted in `localStorage['dock.h']`). Open/close animates `grid-template-rows` over `--m-panel --ease-out` (close: `--m-out --ease-in`).
- Bar: "Tasks" at 500 weight, then the last or running task as text in `--ink-2` (truncated), then the running count, with a chevron on the right. When there are no tasks it shows only "Tasks" and no sentence. The bar is a `<button aria-expanded aria-controls="dock-log">`.
- Log table columns: **Start | End | Node | User | Description | Status**. Times are `HH:MM:SS` (`toLocaleTimeString(currentLang(), {hourCycle:'h23'})`). Node = `system.hostname`, User = `session.user`, Description = a localized task label with the object name ("Restart Media server", "Create storage media"). Status is a dot + "OK" / "Error: <message>" / spinner + "Running" (+ "42 %" when progress is known). Rows are 28 px, newest first.
- Sources:
  1. Every mutating API call from api.js (already evented, api.js:28-42), with `end` and the error text kept.
  2. The update agent: while `/system/update/status.operation` is non-null, a synthetic row "Download/Install/Roll back update <version>" with progress. It is polled every 2 s while running and every 10 s otherwise.
  3. A pool rebuild: `storage.pools[].health.rebuild >= 0` gives a synthetic running row "Rebuild <pool>" with %.
- Persistence: the last 50 entries go to `sessionStorage['tasks']`. The open log's footer caption reads: "This browser's tasks only. The server does not keep a task history yet." (ru/uk in §4.10).
- A row click opens a detail pane to the right of the log (width 40 %): method, path, HTTP status, error code and message (mono for path).
- Live: `<div id="dock-live" class="sr-only" role="status">` announces only transitions (running→ok/failed).

### 3.7 Toasts (glass dense)

- Position: top-right, `top: calc(var(--header) + var(--s3)); right: var(--s4)`, width `min(360px, 100vw - 32px)`, max 3 (the oldest is dropped).
- Shape: radius `--r-float`, min-height 40 px, padding 8 px 12 px, a dot `<span>` (not `::before`, which now belongs to the glass rim), text, and a 24×24 ghost close button.
- Timing: ok/info 5 s, paused on pointerenter and focusin. Errors (`bad`) stay until dismissed and are also written into the task's log row.
- Enter `rise 180ms --ease-out` (from `translateY(-6px)`, opacity 0). Exit `.leaving` `sink 140ms --ease-in`, then remove on `animationend` (immediately under reduced motion).
- `#toasts` stays the only polite region, so remove the per-toast `role`. Bad toasts are also copied into `<div id="alerts" class="sr-only" role="alert">`.

### 3.8 Dialogs (glass dense)

- Use the native `<dialog>` with `showModal()`: it gives the focus trap, Escape, `::backdrop` and an inert page. The dialog is `width: min(480px, 100vw - 32px)` (wizards 560 px), `max-height: calc(100dvh - 32px)`, radius `--r-float`, padding 20 px.
- `::backdrop { background: rgb(0 0 0 / .38); }`, fading in over `--m-panel` and out over `--m-out`.
- Enter: `rise 220ms --ease-out` from `translateY(8px) scale(.98)`. Exit: add `.closing`, `sink 140ms --ease-in`, then `close()` on `animationend`.
- The `<h2 id>` title is referenced by `aria-labelledby`. Buttons sit right-aligned: Cancel first, then the action. The action is `.primary` or `.danger` and its label names the action ("Shut down server", "Delete user anna", "Disconnect HomeWiFi").
- Enter in a text input submits only if the action is `primary`. In a `danger` dialog, Enter does nothing (the pool wizard's "Create storage" erases disks).
- Form errors: each field has a hint id and an error id linked with `aria-describedby`. On failure set `aria-invalid="true"`, focus the field and show the error under it with `role="alert"`.
- `ui.js` keeps a `Set` of open dialogs and exports `closeAllDialogs()`, which `renderLogin()` calls on session expiry.

### 3.9 Glass recipe

```css
.glass { position: relative; isolation: isolate; background: var(--glass-tint);
  -webkit-backdrop-filter: blur(var(--glass-blur)) saturate(var(--glass-sat)) brightness(var(--glass-bright));
          backdrop-filter: blur(var(--glass-blur)) saturate(var(--glass-sat)) brightness(var(--glass-bright));
  box-shadow: var(--glass-shadow); }
.glass.dense { background: var(--glass-tint-dense); }
/* rim: bright at the top edge, fades toward the bottom (edge only, never the surface) */
.glass::before { content: ""; position: absolute; inset: 0; padding: 1px; border-radius: inherit; pointer-events: none;
  background: linear-gradient(180deg, rgb(244 244 245/.28), rgb(244 244 245/.06) 45%, rgb(244 244 245/.12));
  -webkit-mask: linear-gradient(#000 0 0) content-box, linear-gradient(#000 0 0); -webkit-mask-composite: xor;
          mask: linear-gradient(#000 0 0) content-box exclude, linear-gradient(#000 0 0); }
.glass::after { content: ""; position: absolute; top: 0; left: 14%; right: 14%; height: 1px; pointer-events: none;
  background: linear-gradient(90deg, transparent, rgb(255 255 255/.40), transparent); }
/* refraction: a child lens so a failed url() never takes the blur down with it */
.glass > .lens { position: absolute; inset: 0; border-radius: inherit; pointer-events: none; padding: 10px;
  -webkit-mask: linear-gradient(#000 0 0) content-box exclude, linear-gradient(#000 0 0);
          mask: linear-gradient(#000 0 0) content-box exclude, linear-gradient(#000 0 0); }
.lg-refract .glass > .lens { backdrop-filter: var(--lens); }  /* --lens: url(#lg-head) etc., set per element */
.head.glass::before { border-radius: 0; background: none; } /* docked header: bottom seam only, no rim */
.head.glass::after { display: none; }

/* matte fallbacks */
@supports not ((backdrop-filter: blur(1px)) or (-webkit-backdrop-filter: blur(1px))) { .glass { background: var(--glass-matte); } }
@media (prefers-reduced-transparency: reduce) {
  .glass { background: var(--glass-matte); backdrop-filter: none; -webkit-backdrop-filter: none; } .glass > .lens { display: none; } }
.no-blur .glass { background: var(--glass-matte); backdrop-filter: none; -webkit-backdrop-filter: none; }
.no-blur .glass > .lens { display: none; }
@media (prefers-contrast: more) {
  .glass { background: var(--shelf); backdrop-filter: none; -webkit-backdrop-filter: none; }
  .glass::before { background: rgb(244 244 245/.55); } .glass::after, .glass > .lens { display: none; } }
```

- Where it is used: `.head` (`glass`, lens `lg-head` scale 14), `dialog` (`glass dense`, `lg-dialog` scale 18), `.toast` (`glass dense`, no lens), `.menu` (`glass dense`, `lg-menu` scale 12). The tree, dock, panels and login card are never glass. Delete app.css:503-505 (which forced menus matte) and app.css:389-397 (the hand-copied drawer glass).
- The lens is a per-element SVG filter built from the app shader's rounded-box SDF (`design/flutter/pa_design/shaders/liquid_glass.frag`). In ui.js, `buildLens(el, id, scale)` runs on a ResizeObserver debounced at 100 ms. For each pixel it computes `d = sdRoundRect(p, half, r)`, `t = clamp(-d/10, 0, 1)`, `bend = (1-t)^2.2`, `n = normalize(∇d)` and `R = 128+127·n.x·bend`, `G = 128+127·n.y·bend`, `B = 128`, `A = 255`. It draws with `putImageData` → `toDataURL` → `<feImage href x=0 y=0 width=W height=H preserveAspectRatio="none">` → `<feDisplacementMap scale=S xChannelSelector="R" yChannelSelector="G">` inside `<filter id=… x=0 y=0 width=100% height=100% primitiveUnits="userSpaceOnUse" color-interpolation-filters="sRGB">`. No colour split. Delete the fractal-noise `#lg-bend` filter (index.html:21-25).
- `lg-refract` is turned on only when `navigator.userAgentData && CSS.supports('backdrop-filter','url(#a)')` (Chromium) and not `.no-blur`, reduced motion, reduced transparency or contrast-more. Replace app.js:185 with this. `.no-blur` defaults to on when `navigator.hardwareConcurrency <= 2` (keep the current rule) and is otherwise the user-menu switch.
- Verification: check in real Chrome, Safari and Firefox, not only headless.

### 3.10 Motion

- Hover and press: `--m-hover --ease-out`. Menus and toasts: `--m-pop` in, `--m-out --ease-in` out. Dialog, drawer and dock: `--m-panel` in, `--m-out` out. A route change in main: `main > * { animation: fade 160ms var(--ease-out) }`. Nothing loops except the spinner.
- Reduced motion: `@media (prefers-reduced-motion: reduce) { *,*::before,*::after { animation-duration: 1ms !important; animation-iteration-count: 1 !important; transition-property: opacity, background-color, border-color, color !important; } .skeleton { animation: none } }`. The spinner becomes a static ring with "…" text. Cross-fades stay.

### 3.11 Polling and request correctness (shell-level)

- Router generation token: `route()` does `const gen = ++routeGen` and passes `ctx.alive = () => gen === routeGen`. `every(ms, fn)` becomes `every(ms, fn, ctx)`: it's a no-op when `!ctx.alive()` or `!main.isConnected`, and it clears itself. Draws skip `replaceChildren` when not alive.
- `api.js call()`: `AbortController` with a 15 s timeout, which throws `ApiError(0,'timeout')` → `t('err.timeout')`. `tryGet` turns it into a per-panel error box, never a frozen page.
- Redraws: rebuild a region only when its JSON changed (as updates already does at pages.js:280). Restore focus by `data-testid` after any rebuild. The graph tooltip state survives (update paths in place).
- `busy(btn, fn)` helper (disabled + `aria-busy`, restored in `finally` if still connected) wraps every action button: Check, Download, Install, Roll back, Restart, Mount/Unmount, Connect/Disconnect, Dismiss, Reboot/Shut down, Save, wizard actions.

---

## 4. Page by page

Copy convention: **en | ru | uk**. Sentence case everywhere, no trailing period on labels, and verbs name the object.

### 4.0 Global copy (all locales)

| key | en | ru | uk |
|---|---|---|---|
| tree.storage | Storage | Хранилище | Сховище |
| tree.drives | Drives | Диски | Диски |
| tree.shares | Shared folders | Общие папки | Спільні папки |
| tree.services | Services | Службы | Служби |
| tree.network | Network | Сеть | Мережа |
| tab.summary | Summary | Обзор | Огляд |
| tab.updates | Updates | Обновления | Оновлення |
| tab.users | Users | Пользователи | Користувачі |
| tab.access | Access | Доступ | Доступ |
| status.ok | All good | Всё в порядке | Усе гаразд |
| status.warn_n | {n} warnings (plural) | {n} предупреждения (plural) | {n} попередження (plural) |
| status.bad_n | {n} problems (plural) | {n} проблемы (plural) | {n} проблеми (plural) |
| status.unknown | Status unknown | Статус неизвестен | Стан невідомий |
| task.title | Tasks | Задачи | Завдання |
| task.none | (no sentence; bar shows only the title) | — | — |
| task.local_only | This browser's tasks only. The server does not keep a task history yet. | Только задачи этого браузера. Сервер пока не хранит историю задач. | Лише завдання цього браузера. Сервер поки не зберігає історію завдань. |
| task.running | Running | Выполняется | Виконується |
| task.ok | Done | Готово | Готово |
| task.failed | Error | Ошибка | Помилка |
| cols (task log) | Start · End · Node · User · Description · Status | Начало · Конец · Узел · Пользователь · Описание · Статус | Початок · Кінець · Вузол · Користувач · Опис · Стан |
| err.timeout | The server did not answer in 15 s. | Сервер не ответил за 15 с. | Сервер не відповів за 15 с. |
| err.load | Could not load. Retry | Не удалось загрузить. Повторить | Не вдалося завантажити. Повторити |
| common.actions (sr-only th) | Actions | Действия | Дії |
| menu.reduce_transparency | Reduce transparency | Без прозрачности | Без прозорості |
| menu.api | API reference | Справка по API | Довідка з API |
| power.reboot | Reboot server | Перезагрузить сервер | Перезавантажити сервер |
| power.poweroff | Shut down server | Выключить сервер | Вимкнути сервер |
| plural rules | use `Intl.PluralRules(currentLang())` for every count in ru/uk | | |

Service titles (client-side by unit name, `svc.name.<unit>`; unknown units fall back to `u.name`):

| unit | en | ru | uk |
|---|---|---|---|
| alpha-media.service | Media server | Медиасервер | Медіасервер |
| alpha-admin.service | Web admin | Веб-панель управления | Вебпанель керування |
| alpha-updated.service | Updates | Обновления | Оновлення |
| smb.service | Shared folders (SMB) | Общие папки (SMB) | Спільні папки (SMB) |
| wsdd.service | Windows network discovery | Видимость в сети Windows | Видимість у мережі Windows |
| avahi-daemon.service | Apple and Linux discovery (mDNS) | Видимость для Apple и Linux (mDNS) | Видимість для Apple і Linux (mDNS) |
| smartd.service | Disk health monitoring | Контроль здоровья дисков | Контроль стану дисків |
| chronyd.service | Clock sync | Синхронизация времени | Синхронізація часу |
| NetworkManager.service | Network | Сеть | Мережа |
| firewalld.service | Firewall | Брандмауэр | Брандмауер |
| sshd.service | Remote terminal (SSH) | Удалённый терминал (SSH) | Віддалений термінал (SSH) |
| cockpit.socket | Cockpit | Cockpit | Cockpit |

One term per locale: Firewall | Брандмауэр | Брандмауер. "Файрвол" and "Админка" are removed everywhere.

### 4.1 Login (matte, no glass)

```
            ┌──────────────────────────── 380 ───┐
            │ ◐  Kinolune OS              English ▾ │   ← language: ghost select, top-right
            │    kinolune                           │   ← hostname from /api/v1/info, --ink-2
            │                                       │
            │ Use the administrator name and        │   ← hint ABOVE the fields, .caption
            │ password you created when installing… │
            │ User name   [______________________]  │
            │ Password    [______________________]  │
            │ [            Sign in              ]   │   ← primary, full width
            │ (error line, role=alert, under button)│
            └───────────────────────────────────────┘
```
- Card: `background: var(--shelf); border: 1px solid var(--seam-strong); border-radius: var(--r-float); box-shadow: 0 24px 48px -24px rgb(0 0 0/.8); padding: 32px 24px; gap: 16px`. No `.glass` class (app.js:22). Page: `place-items: center`; phone: `place-items: start center; padding-top: 18vh`.
- Inputs get `autocomplete="username"` / `"current-password"` and a single focus ring (§2). Fix the select background bug (app.css:306, :346).
- Language picks from localStorage, then `/api/v1/info.language` (server change §9), then `navigator.languages` (ru/uk/en), then en.
- States: submitting → button busy. 401 → "Wrong name or password." | "Неверное имя или пароль." | "Невірне ім’я або пароль." Not admin (server sends the Russian `NotAdminMessage`, handlers.go:33) → map the 403 code to "This account has no administrator rights." | "У этой учётной записи нет прав администратора." | "Цей обліковий запис не має прав адміністратора." Network error → err.load.
- Copy: login.hint = "Use the administrator name and password you created when installing Kinolune OS." | "Войдите под именем и паролем администратора, созданными при установке Kinolune OS." | "Увійдіть з іменем і паролем адміністратора, створеними під час встановлення Kinolune OS." The subtitle "Server management" is replaced by the hostname.

### 4.2 Node › Summary (`#/node`, replaces Dashboard)

Object header: `● kinolune` · "Kinolune OS 0.1.0 · running for 3 d 4 h" · actions **[Reboot server] [Shut down server]** (the only place power actions live) + **[Cockpit]** (ghost, opens a new tab, enabled only when the cockpit opening is open; otherwise disabled with the tooltip from §4.9).

```
┌ Health strip (full width, 56 px, --shelf, no border colour) ─────────────────────────────┐
│ ● Needs attention                       1 service stopped · 2 disks wearing out · Media   │
│   (--t-xl/500)                          library almost full   (each a link to the object) │
└───────────────────────────────────────────────────────────────────────────────────────────┘
┌ Status (7/12) ──────────────────────────────┐ ┌ Notices (5/12) ──────────────── All ▸ ┐
│ CPU        [meter] 25 % · 2 cores           │ │ ● Media library almost full    09:05  ⋯│
│ Load       0.50 · 0.40 · 0.30               │ │ ● Disk WDC WD40EFRX wearing out 09:05 ⋯│
│ Memory     [meter] 4.1 GB of 16 GB          │ │  (max 6 rows; Dismiss in ⋯ menu)       │
│ Data pool  media · /srv/media · 1.2 TB free │ └────────────────────────────────────────┘
│ ────────────────────── (two columns at ≥1280)│
│ Uptime     3 d 4 h      Kernel   6.12.4 (mono)│
│ Kinolune OS 0.1.0       Image    45.20261201.1 (build 1 Dec 2026)                       │
│ Channel    Stable       Installed 25 Nov 2026                                           │
│ TLS fingerprint  AB:CD:…:EF (mono, truncated)  [copy]                                   │
└─────────────────────────────────────────────┘
┌ Storage ──────────────────────────────────────────────────────────────────────────────────┐
│ Name              State           Used                         Free      Temp             │
│ ● media  (pool)   Healthy         [meter 66 %]                 1.2 TB    —                │
│ ● Samsung SSD 980 Healthy         system                       —         38 °C            │
│ ● SanDisk Ultra   Failing         —                            —         —                │
│ ● WDC WD40EFRX    Wearing out     —                            —         35 °C            │
└───────────────────────────────────────────────────────────────────────────────────────────┘
┌ Load, last hour ── CPU 25 % ──┬── Memory 4.1/16 GB ──┬── Network ↑30 KB/s ↓102 KB/s ──┬── Disk I/O r 0 w 160 KB/s ┐
│ 72 px plot                    │                      │                                 │                           │
└──── axis "60 min · 30 min · now" once, under the row ─────────────────────────────────────────────────────────────┘
```
- The Status panel is a `.kv` grid, 24 px rows, values tabular. CPU = `load[0]/cpus` as a meter. Memory = `memory_total - memory_available`. Data pool from `install.data_pool`, `install.data_pool_path` and `/storage` free/size. Kinolune OS = `system.os_version`. Image = `update.current_version`, with the build date parsed from `NN.YYYYMMDD.N` via `dateTime()`. Channel = `install.update_channel`. Installed = `install.installed_at`. Leave out swap, root FS and boot mode (the API doesn't have them; see §9).
- Storage rows link to their objects (`data-href`). This replaces the bay cards (delete `.bays`/`.bay`). Status words come first so truncation never removes them.
- Graphs: 4 columns at ≥1280 px, 2×2 below. Plot 72 px, `background: transparent`, a bottom seam only, area fill `color-mix(in oklab, var(--ink) 6%, transparent)`, line 1.25 px `--ink`, second series 1.25 px `--ink-3` solid (no dash). A max-value label at top-left inside the plot (`--t-sm`, `--ink-3`). The axis appears once under the row. The title shows the "last N min" span until 60 min of data exist. The tooltip time uses `currentLang()` with h23. `aria-label` = "CPU: now 25 %, peak 41 % over 60 min", and Left/Right move the cursor when the plot is focused.
- Health strip logic:
  - Sources: unread notices, failed services, drives with `health.status != ok`, pools with `health.state != ok`. Deduplicate: drop `disk_smart`/`raid_*` notices whose `params.disk` matches a drive already counted. The headline count is distinct affected objects.
  - If any of `/notices`, `/services` or `/disks` failed: `warn`, "Some checks could not run: {n}" | "Не удалось проверить: {n}" | "Не вдалося перевірити: {n}" with Retry. Never show "All good" in that case.
  - OK: "All good" | "Всё в порядке" | "Усе гаразд" with the meta "No problems found" | "Проблем не найдено" | "Проблем не знайдено".
  - Cause fragments: "{n} service stopped" | "остановлена {n} служба" | "зупинено {n} службу" (plural forms); "{n} disks wearing out" | "{n} диска изнашиваются" | "{n} диски зношуються"; "{n} disks failing" | "{n} диска выходят из строя" | "{n} диски виходять з ладу"; "media library almost full" | "медиатека почти заполнена" | "медіатека майже заповнена". Prefix "Needs attention:" | "Требует внимания:" | "Потребує уваги:".
  - The same computed health (`store.health`) drives the tree node dot, the header pill and the browser title prefix ("● " is not used; the title stays plain).
- Notices panel: each row has a dot, a localized title, the time (`HH:MM` today, else the date) and a ⋯ menu (Dismiss). Body copy:
  - disk_smart (client-side; the model is resolved by `params.disk` → `/disks` device): title "Disk {model} is wearing out" | "Диск {model} изнашивается" | "Диск {model} зношується"; body "Copy important files and plan to replace the disk." | "Скопируйте важные файлы и запланируйте замену диска." | "Скопіюйте важливі файли та заплануйте заміну диска."; the raw smartd message goes under a "Details" | "Подробности" | "Подробиці" `<details>`.
  - Space: title "{name} is almost full" | "{name} почти заполнена" | "{name} майже заповнена" (name = "Media library" | "Медиатека" | "Медіатека" when the path is the media root, else the path in mono); body "{percent} % used, {free} left. Delete what you have watched or add a disk." | "Занято {percent} %, осталось {free}. Удалите просмотренное или добавьте диск." | "Зайнято {percent} %, лишилося {free}. Видаліть переглянуте або додайте диск." `{free}` is formatted client-side with `bytes()` from `free_bytes` (§9). Fall back to the server string only when `free_bytes` is absent.
  - Scrub errors: append the link "Open log" | "Открыть журнал" | "Відкрити журнал" → `#/services/alpha-scrub.service/journal` (if the unit exists, else no link).
  - notice.read → "Dismiss" | "Скрыть" | "Приховати".
- States: loading shows skeleton rows sized like the final panels. Each panel shows its own error box (`errBox`) with Retry, so one failure never hides another panel (fix pages.js:180,186). Empty notices: "No notices" | "Уведомлений нет" | "Сповіщень немає".
- Copy: dash.load "Load" | "Нагрузка" | "Навантаження" (shown only in the Status table); up_for "Running for {d}" | "Работает {d}" | "Працює {d}".

### 4.3 Node › Updates (`#/node/updates`)

```
┌ Update ─────────────────────────────────────────────┐ ┌ What's new in 0.1.1 ─────────┐
│ ● Update available                 [Install now] [⋯] │ │ Faster library scans. HDMI   │
│ Installed   0.1.0 (build 1 Dec 2026)   45.20261201.1 │ │ audio fixed.                 │
│ Available   build 18 Dec 2026          45.20261218.1 │ │ Download size: 734 MB        │
│ Previous    build 20 Nov 2026  45.20261120.1 [Roll back]│ └──────────────────────────────┘
│ Channel     Stable                                   │
│ Last check  19 Dec 2026, 07:05          [Check now]   │
│ (progress bar + step text while operation != null)   │
│ caption: The new version installs next to the current one … (was "How it works" panel) │
└──────────────────────────────────────────────────────┘
┌ Settings ─────────────────────────────────────────────────────────────────────────────┐
│ Channel [Stable ▾]   When an update is out [Download only ▾]   Maintenance window [03:00–05:00] │
│ caption …                                                                     [Save] │
└───────────────────────────────────────────────────────────────────────────────────────┘
```
- Primary action, one at a time: not downloaded → "Download update"; downloaded → "Install now"; operation running → none. The ⋯ menu holds "Install in maintenance window" and "Check for updates". "Roll back" is a `button.small.danger` on the Previous row only, with a confirm dialog. "All releases" moves to a link in the "What's new" panel header.
- Versions: the build date is the visible value (sans, tabular). The raw `45.x` sits in `--ink-3` mono beside it, labelled "Image" | "Образ" | "Образ" in the tooltip. Fix the mono/sans mismatch at pages.js:303-306.
- The settings form is built once outside `draw()`. Polls update only the status panel, and while the form is dirty or focused, it is never rebuilt (fix pages.js:280-282, 319). The Save button is disabled until dirty.
- Keep `data-testid="upd-state"` with `data-state` on the status line (e2e).
- Copy: upd.check "Check for updates" | "Проверить обновления" | "Перевірити оновлення"; upd.download "Download update" | "Скачать обновление" | "Завантажити оновлення"; upd.apply "Install now" | "Установить сейчас" | "Встановити зараз"; upd.apply_window "Install in maintenance window" | "Установить в окно обслуживания" | "Встановити у вікно обслуговування"; upd.rollback "Roll back" | "Откатить" | "Відкотити"; upd.auto "When an update is out" | "Когда выходит обновление" | "Коли виходить оновлення"; upd.about_text stays, but as a caption.
- States: `operation` running shows a progress bar + "Downloading… 42 %" and also appears in the task dock. An error from the agent goes in an `.alert.bad` in the panel with the agent message.

### 4.4 Network (`#/network`, `#/network/<iface>`)

Group view `#/network`:
```
Object header: Network · "Internet available" chip     actions: Wi-Fi [switch] (only if a wifi device exists)
┌ Network ports ───────────────────────────────────────────────────────────────────┐
│ Port     Kind    State          IPv4             Gateway       DNS          MAC (mono) │
│ enp1s0   Cable   ● Connected    192.168.1.20/24  192.168.1.1   192.168.1.1  52:54:…    │
│ wlp2s0   Wi-Fi   ○ Not connected —               —             —            52:54:…    │
└───────────────────────────────────────────────────────────────────────────────────┘
┌ Saved networks ──────────────────────────────────────────────────────────────────┐
│ Name                    Kind    Address           State       [Connect/Disconnect] │
│ Wired connection 1      Cable   Automatic (DHCP)  ● Active    [Disconnect]        │
└───────────────────────────────────────────────────────────────────────────────────┘
```
Interface object `#/network/<iface>`: header `● enp1s0 · Cable · 192.168.1.20/24`. Tabs: **Summary** (kv: MAC, IPv4, IPv6, gateway, DNS, state) and **Saved networks** (the connections whose `device` matches; the Wi-Fi switch lives in the wlp* header actions).
- Kind map (`net.kind.*`): ethernet / 802-3-ethernet → "Cable" | "Кабель" | "Кабель"; wifi / 802-11-wireless → "Wi-Fi"; bridge → "Bridge" | "Мост" | "Міст"; other → "Other" | "Другое" | "Інше" (fixes pages.js:343, 350).
- States, sentence case: "Connected" | "Подключено" | "Підключено"; "Not connected" | "Не подключено" | "Не підключено"; "Unavailable" | "Недоступно" | "Недоступно"; "Not managed" | "Не управляется" | "Не керується"; "Connecting…" | "Подключение…" | "Підключення…"; unknown "Unknown" | "Неизвестно" | "Невідомо".
- DHCP → "Automatic (DHCP)" | "Автоматически (DHCP)" | "Автоматично (DHCP)". NM auto names matching `/^(Wired connection|Проводное подключение|Дротове з’єднання|Дротове підключення) (\d+)$/` show as "Wired connection {n}" | "Проводное подключение {n}" | "Дротове підключення {n}". All other connection ids are user data, shown as they are.
- Disconnect confirm: title and OK "Disconnect {name}" | "Отключить {name}" | "Від’єднати {name}"; net.up_btn "Connect" | "Подключить" | "Під’єднати"; uk net.down "Від’єднати" (no longer collides with power "Вимкнути сервер").
- Poll: through the store every 10 s. After the Wi-Fi switch or Connect/Disconnect, refresh `network` + `connections`.
- Empty: "No network ports found." | "Сетевые порты не найдены." | "Мережеві порти не знайдено."

### 4.5 Node › Users (`#/node/users`, feature `users`)

```
Header actions (tab toolbar, right): [Add user]
┌ Users ──────────────────────────────────────────────────────────┐
│ Login (sans)   Full name      Role            Shared folders  ⋯ │
│ anna (you)     Anna …         Administrator   ● Yes           ⋯ │
└─────────────────────────────────────────────────────────────────┘
```
- The row ⋯ menu holds "Change password", "Make administrator" / "Remove administrator rights", separator, "Delete user" (`--led-bad` text, confirm dialog with type-to-confirm). For `u.name === session.user`, "Remove administrator rights" and "Delete user" are disabled with the title "You can't do this to your own account." | "Нельзя сделать это со своей учётной записью." | "Не можна зробити це зі своїм обліковим записом."
- Copy: users.add "Add user" | "Добавить пользователя" | "Додати користувача"; change password "Change password" | "Сменить пароль" | "Змінити пароль"; users.grant "Make administrator" | "Сделать администратором" | "Зробити адміністратором"; users.revoke "Remove administrator rights" | "Отнять права администратора" | "Забрати права адміністратора"; column "Role" | "Роль" | "Роль"; values "Administrator" | "Администратор" | "Адміністратор" / "User" | "Пользователь" | "Користувач".
- Dialogs follow §3.8 for errors. askAdminPassword with an empty submit shows `users.password_required` under the field.
- Empty: "No users yet. Add one so family members can open shared folders." | "Пользователей пока нет. Добавьте, чтобы семья могла открывать общие папки." | "Користувачів поки немає. Додайте, щоб родина могла відкривати спільні папки."
- Poll every 30 s via the store.

### 4.6 Shared folders (`#/shares`, `#/shares/<name>`, feature `sharing`)

Group view: a table with Name (localized) | Windows address | Mac address | Access, each address with a 24 px copy button. Rows link to the share object.
Share object: header `Media library · \\kinolune\Media`. The Summary tab is a kv: Path (mono), Windows `\\host\Media`, Mac `smb://host.local/Media` (copy buttons), and a settings row (§5 settings-row) for "Open without password" (Media, `media_guest_read`) or "Time Machine backups" (TimeMachine, `time_machine`).
- Labels by share name, ignoring `s.comment` (pages.js:468): Media "Media library" | "Медиатека" | "Медіатека"; Users "Personal folders" | "Личные папки" | "Особисті папки"; TimeMachine "Time Machine backups" | "Резервные копии Time Machine" | "Резервні копії Time Machine".
- share.how caption: "Windows: paste the address into File Explorer. Mac: in Finder choose Go → Connect to Server and paste the smb:// address." | "Windows: вставьте адрес в Проводник. Mac: в Finder выберите «Переход → Подключение к серверу» и вставьте адрес smb://." | "Windows: вставте адресу в Провідник. Mac: у Finder виберіть «Перейти → Під’єднатися до сервера» і вставте адресу smb://."
- SSH moves out to Node › Access.
- States: SMB service failed → a `.alert.bad` at the top: "File sharing is stopped. Restart it from Services." | "Общий доступ к файлам остановлен. Перезапустите его в разделе «Службы»." | "Спільний доступ до файлів зупинено. Перезапустіть його в розділі «Служби»." with a link to `#/services/smb.service`.

### 4.7 Storage (`#/storage`, pool, drive objects)

Group view `#/storage`:
```
Object header: Storage · "1 pool · 3 drives"                      actions: [Create storage]
┌ Storage pools ─────────────────────────────────────────────────────────────────┐
│ Name   Layout  State        Used                      Free     Size           │
│ media  RAID1   ● Healthy    [meter 66 %]              1.2 TB   3.6 TB         │
└────────────────────────────────────────────────────────────────────────────────┘
  (empty: pool.none text + [Create storage] in the panel body)
┌ Drives ────────────────────────────────────────────────────────────────────────┐
│ Model              Kind          Size    Temp    Hours in use  Damaged sectors  State          │
│ Samsung SSD 980 [System]  SSD · NVMe  500 GB  38 °C  4 211     0                ● Healthy      │
│ SanDisk Ultra      USB flash     64 GB   —       —             0                ● Failing — replace │
│ WDC WD40EFRX       HDD · 5400 rpm 4 TB   35 °C   36 000        8                ● Wearing out  │
└────────────────────────────────────────────────────────────────────────────────┘
┌ Free disks ─── (from /storage disks[]; shown only if any) ──────────────────────┐
```
Pool object `#/storage/pool/<name>`: header `● media · RAID1 · 1.2 TB free of 3.6 TB`, with the action "Replace disk" enabled only when a member is failed or missing (opens the existing replace wizard).
- Tab **Summary**: kv (Layout, State, Size, Used meter, Free, Path, Rebuild progress bar when `health.rebuild >= 0`).
- Tab **Members**: table Device (mono) | ID | State | Errors.

Drive object `#/storage/drive/<device>`: header `● WDC WD40EFRX · 4 TB · Wearing out`.
- Tab **Summary**: kv (Vendor, Model, Serial (mono), Bus, Speed, Size, System/Removable).
- Tab **Health**: kv (State, Temperature, Hours in use, Damaged sectors), then `problems[]` as warn rows.
- Tab **Partitions**: table Device (mono) | File system | Label | Mounted at (mono) | [Mount/Unmount].
- The row expander and the focusable `tr.drive` are removed (pages.js:623-624, app.css:471-472). The drive name is an `<a>` to the object.
- Kind (pages.js:628): `rpm > 0` → "HDD · {n} rpm" | "HDD · {n} об/мин" | "HDD · {n} об/хв"; `rpm === -1` → "HDD"; removable && `rpm === 0` && bus usb → "USB flash" | "USB-флешка" | "USB-флешка"; `rpm === 0` && bus nvme → "SSD · NVMe"; `rpm === 0` → "SSD"; else "—". Bus labels uppercase: USB, SATA, NVMe.
- Health words: ok "Healthy" | "В порядке" | "Справний"; warning "Wearing out" | "Изнашивается" | "Зношується"; failing "Failing — replace" | "Выходит из строя" | "Виходить з ладу"; unknown "No data" | "Нет данных" | "Немає даних". Columns: "Damaged sectors" | "Повреждённые секторы" | "Пошкоджені сектори"; "Hours in use" | "Наработка, ч" | "Напрацювання, год". Tags: "System" | "Системный" | "Системний", "Removable" | "Съёмный" | "Знімний".
- Copy: pool.title "Storage pools" | "Хранилища" | "Сховища"; pool.create "Create storage" | "Создать хранилище" | "Створити сховище"; pool.none "Combine disks into one storage space for films and shows, with or without a backup copy. Free disks: {n}." | "Объедините диски в одно хранилище для фильмов и сериалов — с резервной копией или без. Свободных дисков: {n}." | "Об’єднайте диски в одне сховище для фільмів і серіалів — з резервною копією або без. Вільних дисків: {n}."; when n=0: "Connect a new disk to create storage." | "Подключите новый диск, чтобы создать хранилище." | "Під’єднайте новий диск, щоб створити сховище." (the button is disabled).
- Poll every 10 s via the store. Mount/Unmount refresh `disks`.

### 4.8 Services (`#/services`, `#/services/<unit>`)

Group view:
```
┌ Services ─────────────────────────────────────────────────────────────────────────┐
│ Name                 Unit (mono)             State          Enabled  Since    PID   Restarts  ⋯ │
│ Media server         alpha-media.service     ● Running      Yes      23 d     812         2  ⋯ │
│ Shared folders (SMB) smb.service             ● Failed       Yes      —        —           2  ⋯ │
└────────────────────────────────────────────────────────────────────────────────────┘
```
- One line per row, 32 px. Since is relative (`Intl.RelativeTimeFormat`) with the full date in `title`. Restarts is numeric, right-aligned, plain unless >2 (then `--led-warn` text). Failed services sort first. The row ⋯ menu holds "Restart {name}" and "Open log".
- Service object: header `● Media server · alpha-media.service · Running since 25 Nov`, action **[Restart]** (confirm only for `alpha-admin.service`: "The admin page will reload." | "Страница управления перезагрузится." | "Сторінка керування перезавантажиться.").
  - Tab **Summary**: kv from `GET /services/{unit}` (active/sub state, since, main PID, restarts, result, unit file state).
  - Tab **Log** (journal inline, replaces the modal at pages.js:660-665): a full-height `--well` panel with mono 12 px lines. Priority 0–3 `--led-bad`, 4 `--led-warn`, others `--ink-2`. The toolbar has Lines [200 ▾ / 1000], a "Follow" switch (re-fetch every 5 s and scroll to the end) and "Copy".
- State words: "Running" | "Работает" | "Працює"; "Failed" | "Сбой" | "Збій"; "Starting…" | "Запускается…" | "Запускається…"; "Stopped" | "Остановлена" | "Зупинена". Enabled: "Yes" | "Да" | "Так" / "No" | "Нет" | "Ні" / "Static" | "Статическая" | "Статична".
- Reboot / Shut down are removed from this page (pages.js:657-658) and live only in the node header.
- Copy: sys.restart_named "Restart {name}" | "Перезапустить: {name}" | "Перезапустити: {name}"; sys.journal "Log" | "Журнал" | "Журнал".

### 4.9 Node › Access (`#/node/access`, replaces Advanced + SSH + firewall openings)

```
┌ Home network access ──────────────────────────────────────────────────────────────┐
│ caption: Devices on your home network can reach the services switched on below.   │
│          The server is closed to the internet.                                     │
│ Service                         Ports (mono)          Allowed                      │
│ Media server                    8487/tcp              [switch]                     │
│ Shared folders (SMB)            445/tcp               [switch]                     │
│ Network discovery               mdns, ws-discovery    [switch]                     │
│ Cockpit                         9090/tcp              [switch]                     │
│ ▸ Firewall zones (read-only, <details>): zone · interfaces · services · ports      │
└───────────────────────────────────────────────────────────────────────────────────┘
┌ Remote terminal (SSH) ────────────────────────────── ● Off / ● On, port 22 open ┐
│ settings-row: Allow SSH sign-in · "Sign-in with an SSH key only, no passwords.   │
│ Keys added: {n}."                                                     [switch]  │
└──────────────────────────────────────────────────────────────────────────────────┘
┌ Cockpit ─────────────────────────────────────────────── ● Idle — starts when opened ┐
│ Tools for Linux administrators: logs, storage, terminal.        [Open Cockpit ↗]   │
│ (if the opening is off: button disabled + caption "Turn on Cockpit access above first.") │
└──────────────────────────────────────────────────────────────────────────────────┘
```
- Each switch has `aria-labelledby` = its service cell id and `aria-describedby` = its ports cell id. `switchEl` gains `labelledby` / `describedby` options (ui.js:190).
- The disabled Cockpit control is a real `<button disabled>` with the caption, not an `<a aria-disabled>` with a live href (pages.js:712).
- After any switch, refresh `firewall` / `ssh`. Poll every 10 s.
- Copy: fw.subtitle "Devices on your home network can reach the services switched on below. The server is closed to the internet." | "Устройства домашней сети видят службы, включённые ниже. Из интернета сервер закрыт." | "Пристрої домашньої мережі бачать служби, увімкнені нижче. З інтернету сервер закритий." (the zone name moves to the zones `<details>`); fw.zones "Firewall zones" | "Зоны брандмауэра" | "Зони брандмауера"; ssh.title "Remote terminal (SSH)" | "Удалённый терминал (SSH)" | "Віддалений термінал (SSH)"; ssh.hint "Sign-in with an SSH key only, no passwords. Keys added: {n}." | "Вход только по SSH-ключу, без пароля. Добавлено ключей: {n}." | "Вхід лише за SSH-ключем, без пароля. Додано ключів: {n}."; ssh.state "Off" | "Выключен" | "Вимкнено" / "On, port 22 open" | "Включён, порт 22 открыт" | "Увімкнено, порт 22 відкрито"; adv.stopped "Idle — starts when opened" | "Ожидает — запустится при открытии" | "Очікує — запуститься під час відкриття"; adv.open "Open Cockpit" | "Открыть Cockpit" | "Відкрити Cockpit"; adv.needs_port "Turn on Cockpit access above first." | "Сначала включите доступ к Cockpit выше." | "Спершу увімкніть доступ до Cockpit вище."; adv.subtitle "Tools for Linux administrators" | "Инструменты для администраторов Linux" | "Інструменти для адміністраторів Linux". Remove adv.not_running.
- "Reduce transparency" and the API link move to the user menu, and the Advanced leaf is dropped.

---

## 5. Responsive

Three tiers. Remove the single 860 px breakpoint (app.css:314-397, 451).

**Desktop ≥1024 px:** as in §3.

**Tablet 768–1023 px:**
- The tree stays visible at `--tree: 220px`, labels truncate with ellipsis, and the meta column is hidden except the dot.
- `.main` padding is 16 px. The Summary Status/Notices pair stacks (Status first). Graphs are 2×2 with 72 px plots.
- Tables keep columns but hide `.opt` cells (MAC, DNS, PID, Since, Hours in use).
- Header: brand text hidden (mark only), crumbs show the last two levels.

**Phone <768 px (Proxmox-mobile pattern):**
- `#/` with no object shows the **tree as the first screen**: full-width list, 48 px rows, dot + label + meta + chevron. Choosing an object pushes its view, and the header shows a back chevron (`aria-label` "Back" | "Назад" | "Назад") + object name instead of crumbs. No drawer, no hamburger, no scrim needed.
- The header has a status dot on the back or brand button when the worst status ≠ ok, and the avatar trigger is 44×44. Replace `font-size:0` hiding (app.css:371-377) with `.sr-only` spans.
- Object header actions collapse into one 44×44 ⋯ button that opens an **action sheet** (glass dense, bottom, 52 px items, the destructive item in `--led-bad` text, Cancel last). Tabs become a horizontally scrolling strip (`overflow-x: auto; scrollbar-width: none`) with a 24 px fade mask at the right edge.
- Tables (`<640px` and all phone): stacked rows. `tr { display: grid; grid-template-columns: 1fr auto; padding: 12px 16px; border-bottom: 1px solid var(--seam) }`. Line 1 is the name (+ mono unit or MAC as a second line); the right cell is the status chip; line 2 is a muted `--t-sm` meta line from the `.opt`/secondary cells joined by " · ". The action is a trailing 44×44 ⋯ (action sheet). Every `<td>` carries `data-label` for the generic renderer. Nothing scrolls sideways. If a horizontally scrolling region remains (journal), it gets `tabindex=0 role=region aria-label`.
- Summary order: health strip (counts as a 3-cell grid of 44 px links: Notices / Services / Disks) → problem objects as compact rows → Status kv (stacked label over value, label `--t-sm --ink-2`) → Storage rows → graphs as a 2×2 of 56 px sparklines (value top-right, no axis; tapping opens the full chart in a sheet).
- Updates: status chip + versions first, then one full-width 44 px primary for the next step; Check / Install in window / Roll back go in the ⋯ sheet.
- Dialogs become bottom sheets: `dialog { width: 100%; max-width: none; margin: auto 0 0; border-radius: var(--r-float) var(--r-float) 0 0; max-height: calc(100dvh - 24px); padding: 20px 16px calc(16px + env(safe-area-inset-bottom)); }`, buttons a full-width column with the primary first and Cancel last, sticky at the bottom. Enter animation `slide-up --m-panel`.
- Dock: a 44 px in-flow bar at the bottom with `padding-bottom: env(safe-area-inset-bottom)`. Opening it shows a full-screen sheet with the log as stacked rows. With no tasks it shows only "Tasks" and the chevron.
- Settings-row component, used everywhere a switch appears: `display: grid; grid-template-columns: 1fr auto; align-items: center; min-height: 56px; gap: 4px 16px`. The title is `--ink`, the description `--ink-2 --t-sm` under the title, the switch in the right column vertically centred. One layout on every page and every size.
- `index.html` viewport: `width=device-width,initial-scale=1,viewport-fit=cover`. The header gets `padding-top: env(safe-area-inset-top)`.
- Touch targets via `@media (pointer: coarse)` (§2): controls, rows and tabs 44 px; `button.small` 36 px high with min-width 44 px; checkboxes/radios 20 px; ≥8 px between a danger button and its neighbour.

---

## 6. Accessibility checklist (WCAG 2.2 AA)

Contrast (computed against the actual surfaces):

| Foreground | floor #08080a | rail #0e0e10 | shelf #141416 | tray #1f1f21 | glass matte #161618 | Use |
|---|---|---|---|---|---|---|
| ink #f4f4f5 | 18.2 | 17.5 | 16.7 | 15.0 | 16.4 | primary text, focus ring |
| ink-2 #96969c | 6.8 | 6.6 | 6.3 | 5.6 | 6.1 | secondary text, th |
| ink-3 #8f8f95 | 6.2 | 6.0 | 5.7 | 5.1 | 5.6 | tertiary, axis, meta, placeholder |
| led-ok #7fbf8e | 9.3 | 9.0 | 8.5 | 7.6 | 8.4 | status dot + text |
| led-warn #d9b36a | 10.1 | 9.7 | 9.3 | 8.3 | 9.1 | status |
| led-bad #e07a7a | 6.9 | 6.6 | 6.3 | 5.7 | 6.2 | status, danger text |
| accent-ink #08080a on accent #f4f4f5 | 18.2 | | | | | primary button |
| ctl-edge #6b6b70 (non-text) | | | 3.47 | | | input border, switch-off, meter outline (well: 3.86) |
| led-off #6b6b70 (non-text) | | | 3.47 | | | off dot |

The old `--ink-3` (#66666b, 3.45:1) is gone, and so are the input border (1.9:1) and switch-off track (2.0:1).

Checklist:
- [ ] Text ≥4.5:1 (table above). Non-text UI boundaries and state indicators ≥3:1. Status is never conveyed by colour alone: every dot has a text label or `aria-label`.
- [ ] Focus visible everywhere: 2 px #f4f4f5 outline, offset 2 px. No `outline: none` without a replacement (delete app.css:471-472). Focused items are never hidden under the header: `scroll-padding-top` (§3.1). The dock is in-flow, so it can't cover focus.
- [ ] One `<h1>` per view (the object name), panel titles `<h2>`, no skipped levels.
- [ ] Live regions: only `#toasts` (polite), `#alerts` (assertive, sr-only), `#dock-live` and `#announce`. None on containers that polling redraws (remove index.html:27).
- [ ] Tree: ARIA tree pattern with roving tabindex and arrow keys (§3.3). Tabs: tablist pattern with arrows. Menus: Escape closes and focus returns to the trigger.
- [ ] Dialogs: native `<dialog>` + `showModal()`, `aria-labelledby`, focus returns to the opener, Enter never fires a `danger` action.
- [ ] Every control has an accessible name: switches via `aria-labelledby`; icon-only buttons via `aria-label` with the object name ("Restart Media server", "Delete user anna"); the sr-only "Actions" in empty `<th>`.
- [ ] Forms: labels bound with `for`, hints and errors via `aria-describedby`, `aria-invalid` on failure, `role=alert` on the error, `autocomplete` on login.
- [ ] Meters: `role=meter`, `aria-label`, `aria-valuetext` ("66 % used, 1.2 TB free"). Graphs: a summary `aria-label` and keyboard cursor.
- [ ] Language of parts: all server strings are now localized client-side. Any remaining raw server text (unknown unit titles, NM ids) is wrapped in `<span lang="und">` only if it isn't Latin/ASCII. `<html lang>` follows `currentLang()`.
- [ ] Targets: ≥24 px everywhere (fine pointer), ≥44 px on coarse pointers.
- [ ] Reduced motion, reduced transparency and increased contrast are all honoured (§3.9, §3.10).
- [ ] Toasts: errors persist until dismissed, the timer pauses on hover/focus, there's a close button.
- [ ] After navigation from the tree, focus moves to the H1 (`preventScroll`) and `#announce` reads the title. On the initial load focus is not moved.

---

## 7. Defect list (must fix)

Paths are relative to `distro/admin/internal/webui/static/` unless noted.

**P0**
1. `js/app.js:132`: the tree node lamp is hard-coded `span.chip.ok`, so it is green while the node needs attention. → `store.health` (§3.3).
2. `js/pages.js:88-99`: the health strip says "All good" when `/notices`, `/services` or `/disks` failed. → an unknown state (§4.2). Also `js/pages.js:180,186`: the services and network panels disappear silently on error, so add `errBox`.
3. `js/app.js:146` + `js/ui.js:31-34` + `js/pages.js:197,323,650,691`: the single global timer race. The old page's `every()` kills the new page's timer and polls a detached `<main>`. → the generation token (§3.11).
4. `app.css:276-279`: the fixed glass dock overlaps content and text shows through it (en-desktop-dashboard.png, ru-phone-system.png), with a 16 px left misalignment. → matte grid row (§3.6).
5. `app.css:100`: `url(#lg-bend)` and `blur()` in one `backdrop-filter`, so a failed url() drops the blur. → separate `.lens` child (§3.9). And `js/app.js:185`: `CSS.supports` checks only syntax.
6. `index.html:27`: `aria-live` on `#app` announces the whole app on every route and poll.
7. `js/ui.js:124-158`: no focus trap or inert page, `aria-label` instead of `aria-labelledby`. `js/ui.js:135`: Enter fires the last (possibly danger) button.
8. `js/pages.js:624` + `app.css:471-472`: focusable `tr.drive` with `outline:none` (1.17:1 focus), announced as a row, not a button. → drive objects with real links.
9. `js/ui.js:190` / `js/pages.js` network firewall switches and advanced switches (`fw-*`, `no-blur`, `fw-cockpit`): no accessible name.
10. Phone tables (`app.css:154` `.scroll` around `js/pages.js:339,347,434,507,644,676`): actions and status columns are clipped with no cue. → stacked rows (§5).
11. Server titles in Russian in the en/uk UI: `js/pages.js:184,664,679,686` (`u.title`), `js/pages.js:468` (`s.comment`). → client i18n by name (§4.0, §4.6).
12. `i18n/uk.json` `net.down` = "Вимкнути", the same as `power.poweroff`. → "Від’єднати" (§4.4).

**P1**
13. `app.css:24,26`: `--shelf`/`--tray` are nearly the same as the floor, so the UI is drawn only with 12 % hairlines. → surface steps (§2).
14. `app.css:32`: `--ink-3` #66666b at 3.45:1. → `var(--pa-text-tertiary)`.
15. `app.css:111,130,142`: input border 1.9:1 and switch-off 2.0:1. → `--ctl-edge`.
16. `app.css:226-228, 257-259, 265-267, 340-341`: glows on lamps and chips (banned).
17. `app.css:159` + `js/app.js:154`: the header sits in its own grid row (glass over nothing), and the shell is rebuilt on every route (glass flicker, user menu closes, focus lost). → build once (§3.1).
18. `js/pages.js:280-282,319`: the updates poll rebuilds the settings form and wipes unsaved edits.
19. `js/pages.js:115-118, 208-218, 353-361, 498-506, 684-688, 79`: action buttons have no busy state, so double POSTs are possible. → `busy()`.
20. `js/api.js:57`: no fetch timeout, so pages can hang on skeletons forever.
21. `js/pages.js:95`: the issue count double-counts a SMART problem as a notice and as a sick disk.
22. `js/pages.js:374,449,486,718`: network, users, sharing and advanced never refresh. → store polling.
23. `js/pages.js:712`: an `aria-disabled` Cockpit link stays clickable and looks enabled.
24. `js/pages.js:628`: `rotation_rpm` of -1 renders "-1 rpm", and USB flash shows as "SSD". → kind map (§4.7).
25. `js/pages.js:343,350`: raw NM types ("802-3-ethernet", "wifi") and lowercase states.
26. `app.css:306,346`: the `background` shorthand on `.login select` / `.head select` kills the chevron.
27. `app.js:112` / `app.css:318`: the closed drawer stays tabbable, with no `aria-expanded`, no Escape and no scrim. (Resolved by the phone pattern in §5, which has no drawer.)
28. `js/pages.js:303-306`: versions mix mono and sans, and two unexplained version schemes appear (0.1.0 vs 45.x). → §4.2/§4.3 labels.
29. `js/pages.js:80` vs `js/pages.js:657-658`: power buttons are duplicated and styled differently. → node header only.
30. `index.html:6`: no `viewport-fit=cover` and no safe-area insets.

**P2**
31. `js/ui.js:112-117`: toasts vanish abruptly, have no close button or hover pause, errors expire after 8 s, and there is a nested live region (`index.html:30` + per-toast role).
32. `js/ui.js:254`: tooltip time uses the browser locale, not `currentLang()`. `js/ui.js:240-241` gives duplicate "0 min ago" labels on short history.
33. `js/ui.js:205`: meter without `aria-label`/`aria-valuetext`. `js/ui.js:231`: graph `aria-label` holds only the series names.
34. `js/pages.js:623`: the drive row toggle refetches before redrawing (obsolete with drive objects; make sure the new tabs render from the store synchronously).
35. `js/pages.js:434-446`: users can revoke or delete their own account from the UI, and there is no empty state.
36. `app.css:499-501`: infinite shimmer skeleton, flashing on fast responses. `.skeleton.head` clashes with `.head`.
37. `app.css:62` and hard-coded 120/150/160/200 ms values: they ignore the `--pa-motion-*` tokens, there are no exit animations, and reduced motion kills the fades too.
38. `app.css:117`: `button:active scale(.97)` jiggles text actions in tables.
39. `js/app.js:117-122`: the user menu doesn't close on Escape, outside click or navigation, and `aria-label` replaces the visible name.
40. `js/ui.js` (renderLogin path) / `js/app.js:175-179`: dialogs stay open over the login page after the session expires. → `closeAllDialogs()`.
41. `index.html:21-25`: the fractal-noise "refraction" is not the app shader. → the SDF lens (§3.9).
42. `app.css:503-505`: menus are forced matte, which contradicts the glass rule.

---

## 8. Rejected ideas

- **Floating glass task dock with a scroll-edge blur band (glass-motion P0 alt).** The task log is data, and DIST-040/distro-ui-bar say tables and data stay on an even matte background. The in-flow grid row fixes the overlap and the focus obscuring for good.
- **Tablet icon rail, 56 px (responsive P0).** Tree leaves are named objects (pool "media", a drive model, a share), and icons can't tell them apart. A 220 px tree keeps "status visible at once" on an iPad.
- **Phone drawer with scrim (responsive, a11y).** Replaced by the tree-as-first-screen push pattern, which keeps the hierarchy and needs no inert/scrim machinery.
- **Glass login card.** There is nothing behind it to refract, so it is matte.
- **Header as a floating inset pill with a 14 px radius.** It conflicts with the docked tree. The header is docked edge-to-edge and the content scrolls under it, so the glass has a reason to be there.
- **Persisting task history on the server / a new tasks endpoint.** No such API exists and DIST-040 says the API stays the same. We use sessionStorage plus synthetic rows from `/system/update/status` and pool rebuild. Server-side history goes to the PR under "Решения владельца".
- **Swap, root FS usage and boot mode in the node Status.** The API doesn't expose them, and faking them is not allowed. Listed as a backend gap.
- **Server-side SMART parsing into attr/value codes (copy P0).** The client already gets `params.disk` and the notice code, which is enough for a localized title/body with the model resolved from `/disks`. The raw smartd text stays under "Details". No Go change.
- **One user-facing version that hides the image number (copy) vs. "Admin 0.1.0 / System image 45.x" (IA).** Decision: "Kinolune OS 0.1.0" + "Image: build {date}" with the raw `45.x` in `--ink-3` mono. Both facts stay, each labelled, and the date is the readable part.
- **Renaming the Proxmox "Summary" to "Overview" in en.** en keeps "Summary" (the Proxmox term admins expect). ru/uk use "Обзор"/"Огляд" because "Сводка/Зведення" reads like a report.
- **"Servers" | "Серверы" as the tree root.** With one node, the root *is* the node. The cluster level appears with DIST-041.
- **Chart dispersion / colour split on the lens.** It reads as a gimmick on a monochrome admin, and the status colours must stay the only colour.
- **A Proxmox-style "Shell" (web terminal).** No API for it. Cockpit is the advanced tool, as a node header action.
- **Translating NetworkManager connection ids in general.** They are user data. Only the NM auto-generated "Wired connection N" pattern is localized.
- **Hiding restart counts of 0–2 on desktop (responsive P2).** The count is useful in a dense admin table. It is shown as a plain right-aligned number and highlighted only above 2. On phone it lives in the meta line.
- **A thick glass variant (current `--pa-glass-thick-*`, 60 px blur, 1.8 saturation).** It muddies near-black and smears the status colours. The regular values in §2 are used instead.

---

## 9. Go server changes (minimal, separate commit)

1. `distro/admin/internal/server/handlers.go:20-27` `info()`: add `"language"` (install language) and `"hostname"` to the unauthenticated `/api/v1/info`, so the login screen can show the right language and hostname. Neither is secret (the hostname is already in mDNS/SMB).
2. `distro/admin/internal/notify/sources.go:64`: add a raw `"free_bytes"` param (decimal string of bytes) next to the formatted `free`, so the client formats sizes in the user's locale. Keep `free` for compatibility.
3. `distro/admin/internal/system/systemd.go:31-52`, `distro/admin/internal/system/firewall.go:38-42`, `distro/admin/internal/samba/samba.go:67-68`: change the Russian `Title`/`Comment` literals to English fallbacks (the UI localizes by unit/opening/share name; Windows clients also see the Samba comment).
4. `distro/admin/internal/server/handlers.go:33` `NotAdminMessage`: return a stable error code (`not_admin`) next to the message, so the client localizes it.

Backend gaps to put in the PR's "Решения владельца" (not implemented): a server-side task history endpoint; swap / root FS / boot mode in `/system`; a media type (ssd|hdd|nvme|flash) in `/disks`.

---

## 10. Done when

- Screenshots for ru/en/uk × desktop/desktoptall/tablet/phone/phonetall × every route (node summary, updates, users, access, storage group, pool, drive (all 3 tabs), shares group + one share, services group + one service with Log, network group + one interface, login, a dialog, a toast, the dock open with a running update). No text collides with text, no raw server strings appear in en/uk, and no element falls outside the viewport on phone.
- The unslop checklist and the design-system-v2 checklist pass. Keyboard-only run: login → open a pool → Members → replace-disk wizard → cancel → services → log → Escape everywhere. Axe shows no violations.
- Glass checked in real Chrome, Safari and Firefox, plus reduced transparency, increased contrast, the `.no-blur` switch and reduced motion.
- `distro/admin/tests/ui_update_rollback.py` passes (`upd-state` test id kept). The QEMU e2e (login, pool, disk replace, update) passes.
- The check is recorded in `docs/checks/` the same day.
