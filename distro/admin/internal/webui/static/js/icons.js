// SPDX-License-Identifier: MPL-2.0
// The signs of Kinolune OS: glyphs of actions, signs of objects, marks of state.
//   icon(name)       glyph of an action: design/icons (lucide, ISC, design/icons/LICENSE-lucide.txt);
//                    power, shield, blink, swap, eject, photo, doc, key, book, truck, pulse, pin, cpu, usb are our own
//   obj(kind, s, c)  sign of an object with its mark: the tree (20 px), 'x24' in tables, 'x40'
//   mark(s, c)       the mark alone, beside a word: triangle, square, arc, ring. Fine has no mark
// Never put the colour of a mark on the object itself.

import { draw } from './dom.js';
import { t } from './i18n.js';

const GLYPHS = {
  'add': '<path d="M5 12h14m-7-7v14"/>',
  'back': '<path d="m12 19-7-7 7-7m7 7H5"/>',
  'blink': '<circle cx="12" cy="12" r="3"/><path d="M12 3v3M12 18v3M3 12h3M18 12h3M5.6 5.6l2.1 2.1M16.3 16.3l2.1 2.1M18.4 5.6l-2.1 2.1M7.7 16.3l-2.1 2.1"/>',
  'book': '<path d="M12 6c-2-1.6-5-2-8-2v14c3 0 6 .4 8 2 2-1.6 5-2 8-2V4c-3 0-6 .4-8 2zM12 6v14"/>',
  'calendar': '<path d="M8 2v3m8-3v3"/><rect width="18" height="18" x="3" y="3" rx="2"/><path d="M3 9h18"/>',
  'cast': '<path d="M2 8V6a2 2 0 0 1 2-2h16a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2h-6M2 12a9 9 0 0 1 8 8m-8-4a5 5 0 0 1 4 4"/><line x1="2" x2="2.01" y1="20" y2="20"/>',
  'check': '<path d="M20 6 9 17l-5-5"/>',
  'chevron-down': '<path d="m6 9 6 6 6-6"/>',
  'chevron-right': '<path d="m9 18 6-6-6-6"/>',
  'chevron-up': '<path d="m18 15-6-6-6 6"/>',
  'clock': '<circle cx="12" cy="12" r="10"/><path d="M12 6v6l4 2"/>',
  'close': '<path d="M18 6 6 18M6 6l12 12"/>',
  'copy': '<rect x="9" y="9" width="12" height="12" rx="2"/><path d="M5 15H4a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1h10a1 1 0 0 1 1 1v1"/>',
  'cpu': '<rect x="6" y="6" width="12" height="12" rx="2"/><path d="M9 3v3M15 3v3M9 18v3M15 18v3M3 9h3M3 15h3M18 9h3M18 15h3"/>',
  'delete': '<path d="M10 11v6m4-6v6m5-11v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6M3 6h18M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2"/>',
  'density': '<path d="M4 6h16M4 10h16M4 14h16M4 18h16"/>',
  'doc': '<path d="M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8z"/><path d="M14 3v5h5M9 13h6M9 17h4"/>',
  'download': '<path d="M12 15V3m9 12v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><path d="m7 10 5 5 5-5"/>',
  'edit': '<path d="M21.174 6.812a1 1 0 0 0-3.986-3.987L3.842 16.174a2 2 0 0 0-.5.83l-1.321 4.352a.5.5 0 0 0 .623.622l4.353-1.32a2 2 0 0 0 .83-.497zM15 5l4 4"/>',
  'eject': '<path d="M12 5l7 8H5z"/><path d="M5 18h14"/>',
  'external-link': '<path d="M15 3h6v6m-11 5L21 3m-3 10v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6"/>',
  'filter': '<path d="M10 20a1 1 0 0 0 .553.895l2 1A1 1 0 0 0 14 21v-7a2 2 0 0 1 .517-1.341L21.74 4.67A1 1 0 0 0 21 3H3a1 1 0 0 0-.742 1.67l7.225 7.989A2 2 0 0 1 10 14z"/>',
  'folder': '<path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>',
  'globe': '<circle cx="12" cy="12" r="10"/><path d="M12 2a14.5 14.5 0 0 0 0 20 14.5 14.5 0 0 0 0-20M2 12h20"/>',
  'hard-drive': '<path d="M10 16h.01m-7.798-4.423a2 2 0 0 0-.212.896V18a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2v-5.527a2 2 0 0 0-.212-.896L18.55 5.11A2 2 0 0 0 16.76 4H7.24a2 2 0 0 0-1.79 1.11zm19.734.436H2.054M6 16h.01"/>',
  'history': '<path d="M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8"/><path d="M3 3v5h5m4-1v5l4 2"/>',
  'home': '<path d="M15 21v-8a1 1 0 0 0-1-1h-4a1 1 0 0 0-1 1v8"/><path d="M3 10a2 2 0 0 1 .709-1.528l7-6a2 2 0 0 1 2.582 0l7 6A2 2 0 0 1 21 10v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/>',
  'info': '<circle cx="12" cy="12" r="10"/><path d="M12 16v-4m0-4h.01"/>',
  'key': '<circle cx="8" cy="15.5" r="4"/><path d="M11 12.5 19 4.5M16 7.5l2.5 2.5"/>',
  'library': '<path d="m16 6 4 14M12 6v14M8 8v12M4 4v16"/>',
  'link': '<path d="M10 13a5 5 0 0 0 7.54.54l3-3a5 5 0 0 0-7.07-7.07l-1.72 1.71"/><path d="M14 11a5 5 0 0 0-7.54-.54l-3 3a5 5 0 0 0 7.07 7.07l1.71-1.71"/>',
  'list': '<path d="M3 5h.01M3 12h.01M3 19h.01M8 5h13M8 12h13M8 19h13"/>',
  'lock': '<rect width="18" height="11" x="3" y="11" rx="2" ry="2"/><path d="M7 11V7a5 5 0 0 1 10 0v4"/>',
  'more': '<circle cx="12" cy="12" r="1"/><circle cx="19" cy="12" r="1"/><circle cx="5" cy="12" r="1"/>',
  'movie': '<rect width="18" height="18" x="3" y="3" rx="2"/><path d="M7 3v18M3 7.5h4M3 12h18M3 16.5h4M17 3v18m0-13.5h4m-4 9h4"/>',
  'music': '<path d="M21 16V3a1 1 0 0 0-1.28-.96l-10 2.917a1 1 0 0 0-.72.96V19"/><circle cx="18" cy="16" r="3"/><circle cx="6" cy="19" r="3"/>',
  'notification': '<path d="M10.268 21a2 2 0 0 0 3.464 0m-10.47-5.674A1 1 0 0 0 4 17h16a1 1 0 0 0 .74-1.673C19.41 13.956 18 12.499 18 8A6 6 0 0 0 6 8c0 4.499-1.411 5.956-2.738 7.326"/>',
  'offline': '<path d="M12 20h.01M8.5 16.429a5 5 0 0 1 7 0M5 12.859a10 10 0 0 1 5.17-2.69m8.83 2.69a10 10 0 0 0-2.007-1.523M2 8.82a15 15 0 0 1 4.177-2.643M22 8.82a15 15 0 0 0-11.288-3.764M2 2l20 20"/>',
  'photo': '<rect x="3" y="4" width="18" height="16" rx="3"/><circle cx="8.5" cy="9.5" r="1.6"/><path d="m4 18 5.2-4.8 3.3 3L16 12.5l5 4.8"/>',
  'pin': '<path d="M9 4h6l-1 6 3 3v2H7v-2l3-3zM12 15v5"/>',
  'play': '<path d="M5 5a2 2 0 0 1 3.008-1.728l11.997 6.998a2 2 0 0 1 .003 3.458l-12 7A2 2 0 0 1 5 19z"/>',
  'power': '<path d="M12 3v9"/><path d="M17.7 6.8a8 8 0 1 1-11.4 0"/>',
  'profile': '<path d="M17.925 20.056a6 6 0 0 0-11.851.001"/><circle cx="12" cy="11" r="4"/><circle cx="12" cy="12" r="10"/>',
  'profiles': '<path d="M18 21a8 8 0 0 0-16 0"/><circle cx="10" cy="8" r="5"/><path d="M22 20c0-3.37-2-6.5-4-8a5 5 0 0 0-.45-8.3"/>',
  'pulse': '<path d="M3 12h4l3-7 4 14 3-7h4"/>',
  'qr-code': '<rect width="5" height="5" x="3" y="3" rx="1"/><rect width="5" height="5" x="16" y="3" rx="1"/><rect width="5" height="5" x="3" y="16" rx="1"/><path d="M21 16h-3a2 2 0 0 0-2 2v3m5 0v.01M12 7v3a2 2 0 0 1-2 2H7m-4 0h.01M12 3h.01M12 16v.01M16 12h1m4 0v.01M12 21v-1"/>',
  'queue': '<path d="M16 5H3m8 7H3m8 7H3m18-3V5"/><circle cx="18" cy="16" r="3"/>',
  'rating': '<path d="M11.525 2.295a.53.53 0 0 1 .95 0l2.31 4.679a2.12 2.12 0 0 0 1.595 1.16l5.166.756a.53.53 0 0 1 .294.904l-3.736 3.638a2.12 2.12 0 0 0-.611 1.878l.882 5.14a.53.53 0 0 1-.771.56l-4.618-2.428a2.12 2.12 0 0 0-1.973 0L6.396 21.01a.53.53 0 0 1-.77-.56l.881-5.139a2.12 2.12 0 0 0-.611-1.879L2.16 9.795a.53.53 0 0 1 .294-.906l5.165-.755a2.12 2.12 0 0 0 1.597-1.16z"/>',
  'refresh': '<path d="M3 12a9 9 0 0 1 9-9 9.75 9.75 0 0 1 6.74 2.74L21 8"/><path d="M21 3v5h-5m5 4a9 9 0 0 1-9 9 9.75 9.75 0 0 1-6.74-2.74L3 16"/><path d="M8 16H3v5"/>',
  'remove': '<path d="M5 12h14"/>',
  'search': '<path d="m21 21-4.34-4.34"/><circle cx="11" cy="11" r="8"/>',
  'server': '<rect width="20" height="8" x="2" y="2" rx="2" ry="2"/><rect width="20" height="8" x="2" y="14" rx="2" ry="2"/><line x1="6" x2="6.01" y1="6" y2="6"/><line x1="6" x2="6.01" y1="18" y2="18"/>',
  'settings': '<path d="M9.671 4.136a2.34 2.34 0 0 1 4.659 0 2.34 2.34 0 0 0 3.319 1.915 2.34 2.34 0 0 1 2.33 4.033 2.34 2.34 0 0 0 0 3.831 2.34 2.34 0 0 1-2.33 4.033 2.34 2.34 0 0 0-3.319 1.915 2.34 2.34 0 0 1-4.659 0 2.34 2.34 0 0 0-3.32-1.915 2.34 2.34 0 0 1-2.33-4.033 2.34 2.34 0 0 0 0-3.831A2.34 2.34 0 0 1 6.35 6.051a2.34 2.34 0 0 0 3.319-1.915"/><circle cx="12" cy="12" r="3"/>',
  'share': '<circle cx="18" cy="5" r="3"/><circle cx="6" cy="12" r="3"/><circle cx="18" cy="19" r="3"/><line x1="8.59" x2="15.42" y1="13.51" y2="17.49"/><line x1="15.41" x2="8.59" y1="6.51" y2="10.49"/>',
  'shield': '<path d="M12 3l8 3v6c0 4.6-3.4 7.8-8 9-4.6-1.2-8-4.4-8-9V6z"/>',
  'shield-check': '<path d="M12 3l8 3v6c0 4.6-3.4 7.8-8 9-4.6-1.2-8-4.4-8-9V6z"/><path d="m8.8 12 2.2 2.2 4.2-4.4"/>',
  'sign-out': '<path d="m16 17 5-5-5-5m5 5H9m0 9H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4"/>',
  'sort': '<path d="m21 16-4 4-4-4m4 4V4M3 8l4-4 4 4M7 4v16"/>',
  'stop': '<rect x="6.5" y="6.5" width="11" height="11" rx="2" fill="currentColor"/>',
  'subtitles': '<rect width="18" height="14" x="3" y="5" rx="2" ry="2"/><path d="M7 15h4m4 0h2M7 11h2m4 0h4"/>',
  'swap': '<path d="M4 8h14M14 4l4 4-4 4"/><path d="M20 16H6M10 12l-4 4 4 4"/>',
  'television': '<path d="M7 21h10"/><rect width="20" height="14" x="2" y="3" rx="2"/>',
  'terminal': '<path d="m5 8 4 4-4 4M12 17h7"/>',
  'truck': '<path d="M3 7h11v9H3zM14 10h4l3 3v3h-7"/><circle cx="7.5" cy="17.5" r="1.8"/><circle cx="17" cy="17.5" r="1.8"/>',
  'unlock': '<rect width="18" height="11" x="3" y="11" rx="2" ry="2"/><path d="M7 11V7a5 5 0 0 1 9.9-1"/>',
  'usb': '<path d="M8 3h8v6H8zM6 9h12v9a3 3 0 0 1-3 3H9a3 3 0 0 1-3-3z"/>',
  // lucide, design/icons/LICENSE-lucide.txt
  'upload': '<path d="M12 3v12m5-7-5-5-5 5m14 7v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/>',
  'laptop': '<path d="M20 16V7a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v9m16 0H4m16 0 1.28 2.55A1 1 0 0 1 20.38 20H3.62a1 1 0 0 1-.9-1.45L4 16"/>',
  'thermometer': '<path d="M14 4v10.54a4 4 0 1 1-4 0V4a2 2 0 0 1 4 0z"/>',
  'headphones': '<path d="M3 14h3a2 2 0 0 1 2 2v3a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-7a9 9 0 0 1 18 0v7a2 2 0 0 1-2 2h-1a2 2 0 0 1-2-2v-3a2 2 0 0 1 2-2h3"/>',
  'rss': '<path d="M4 11a9 9 0 0 1 9 9M4 4a16 16 0 0 1 16 16"/><circle cx="5" cy="19" r="1"/>',
  'utensils': '<path d="M3 2v7c0 1.1.9 2 2 2h4a2 2 0 0 0 2-2V2M7 2v20M21 15V2a5 5 0 0 0-5 5v6c0 1.1.9 2 2 2zm0 0v7"/>',
  'smartphone': '<rect width="14" height="20" x="5" y="2" rx="2"/><path d="M12 18h.01"/>',
  'visible': '<path d="M2.062 12.348a1 1 0 0 1 0-.696 10.75 10.75 0 0 1 19.876 0 1 1 0 0 1 0 .696 10.75 10.75 0 0 1-19.876 0"/><circle cx="12" cy="12" r="3"/>',
  'wifi': '<path d="M12 20h.01M2 8.82a15 15 0 0 1 20 0M5 12.859a10 10 0 0 1 14 0m-10.5 3.57a5 5 0 0 1 7 0"/>',
};

const SIGNS = {
  // A house with two shelves of servers: the whole home.
  datacenter: '<path class="b" d="M3 10.3 10.5 4.3a2.4 2.4 0 0 1 3 0L21 10.3V18.5a2.5 2.5 0 0 1-2.5 2.5h-13A2.5 2.5 0 0 1 3 18.5z"/><path class="l" d="M7.3 12.3h9.4M7.3 16.7h9.4"/><path class="d" d="M6.8 11.3h2v2h-2zM6.8 15.7h2v2h-2z"/>',
  // A case with bays.
  server: '<rect class="b" x="2.5" y="5" width="19" height="14" rx="3.5"/><path class="l" d="M6.5 8.8v6.4M10 8.8v6.4M13.5 8.8v6.4"/><circle class="d" cx="17.8" cy="12" r="1.2"/>',
  // Three disks on one line.
  pool: '<rect class="b" x="3" y="4" width="5" height="12.5" rx="1.7"/><rect class="b" x="9.5" y="4" width="5" height="12.5" rx="1.7"/><rect class="b" x="16" y="4" width="5" height="12.5" rx="1.7"/><path class="l" d="M3 20.2h18"/>',
  disk: '<rect class="b" x="5" y="2.8" width="14" height="18.4" rx="3"/><circle class="l" cx="12" cy="9.8" r="4.2"/><circle class="d" cx="12" cy="9.8" r="1.1"/><path class="l" d="M9 17.8h3"/>',
  // No platter: a board with a contact edge.
  ssd: '<rect class="b" x="5" y="2.8" width="14" height="18.4" rx="3"/><path class="l" d="M8.5 7.5h7M8.5 11h7"/><path class="l" d="M9 21v-3M12 21v-3M15 21v-3"/>',
  folder: '<path class="b" d="M3 7.5a2.5 2.5 0 0 1 2.5-2.5h3.7l2.3 2.6h7A2.5 2.5 0 0 1 21 10.1v6.4a2.5 2.5 0 0 1-2.5 2.5h-13A2.5 2.5 0 0 1 3 16.5z"/><path class="l" d="M3.5 11.4h17"/>',
  // A box with a lid.
  container: '<path class="b" d="M6.4 4h11.2L20.5 9v9a2.5 2.5 0 0 1-2.5 2.5H6A2.5 2.5 0 0 1 3.5 18V9z"/><path class="l" d="M3.8 9h16.4M10 12.8h4"/>',
  // A router and its waves.
  network: '<rect class="b" x="3" y="13" width="18" height="7.5" rx="2.6"/><path class="l" d="M8.6 9.9a5 5 0 0 1 6.8 0M5.8 7a9.3 9.3 0 0 1 12.4 0"/><circle class="d" cx="7.5" cy="16.8" r="1.1"/><path class="l" d="M12 16.8h5"/>',
  person: '<circle class="b" cx="12" cy="12" r="9.2"/><circle class="l" cx="12" cy="9.7" r="3"/><path class="l" d="M6.6 18.3c.9-2.7 2.9-4 5.4-4s4.5 1.3 5.4 4"/>',
  // A frame with the corners of film.
  library: '<rect class="b" x="2.8" y="4.5" width="18.4" height="15" rx="3"/><path class="f" d="m10.2 8.9 5 3.1-5 3.1z"/><path class="l" d="M6.3 4.5v3.2H2.8M17.7 4.5v3.2h3.5M6.3 19.5v-3.2H2.8M17.7 19.5v-3.2h3.5"/>',
  // A disk with an arrow back.
  backup: '<path class="b" d="M12 3.2a8.8 8.8 0 1 1-8.3 5.9"/><path class="l" d="M3.3 4.2v5h5"/><circle class="l" cx="12" cy="12" r="2.9"/><circle class="d" cx="12" cy="12" r=".9"/>',
  system: '<rect class="b" x="4.5" y="4.5" width="15" height="15" rx="3.4"/><rect class="l" x="9" y="9" width="6" height="6" rx="1.4"/><path class="l" d="M9 1.8v2.7M15 1.8v2.7M9 19.5v2.7M15 19.5v2.7M1.8 9h2.7M1.8 15h2.7M19.5 9h2.7M19.5 15h2.7"/>',
};

// The same outline is the mark and, stroked in black, its cut in the object behind it.
const MARKS = {
  warn: ['M-1.3-4.7a1.5 1.5 0 0 1 2.6 0L5.5 2.7a1.5 1.5 0 0 1-1.3 2.3h-8.4A1.5 1.5 0 0 1-5.5 2.7z', '<path class="m-ink" d="M0-2v2.8M0 3v.01"/>'],
  bad: ['M-3-5h6a2 2 0 0 1 2 2v6a2 2 0 0 1-2 2h-6a2 2 0 0 1-2-2v-6a2 2 0 0 1 2-2z', '<path class="m-ink" d="m-2-2 4 4m0-4-4 4"/>'],
  off: ['M0-4.5a4.5 4.5 0 1 1-.01 0z', ''],
  busy: ['M0-4.5a4.5 4.5 0 1 1-.01 0z', '<path class="m-run" d="M0-4A4 4 0 1 1-4 0"/>'],
};

/** What a mark means, for a screen reader. */
export const said = (s) => ({ warn: t('mark.warn'), bad: t('mark.bad'), off: t('mark.off'), busy: t('mark.busy'), unknown: t('mark.unknown') })[s] || '';
const RANK = { bad: 4, warn: 3, busy: 2, off: 1, ok: 0 };
/** The worse of states for a closed group: only trouble climbs the tree. */
export const worst = (list) => list.reduce((a, b) => (RANK[b] > 2 && RANK[b] > RANK[a] ? b : a), 'ok');

export const glyph = (n) => GLYPHS[n] || '';
const marked = (s) => s in MARKS;
export const icon = (n, c = '') => draw(`<svg class="i ${c}" viewBox="0 0 24 24" aria-hidden="true" focusable="false"><use href="#i-${GLYPHS[n] ? n : 'info'}"/></svg>`);
/** The sign of an object with its mark. */
export const obj = (kind, s = 'ok', c = '') => draw(`<svg class="o ${s} ${c}" viewBox="0 0 24 24" aria-hidden="true" focusable="false"><g class="sign"${marked(s) ? ` mask="url(#cut-${s})"` : ''}><use href="#o-${SIGNS[kind] ? kind : 'system'}"/></g>${marked(s) ? `<use href="#m-${s}" transform="translate(18.2 18.2) scale(${c === 'x40' ? 0.96 : 1.15})"/>` : ''}</svg>`);
/** The mark alone, or null when there is nothing to mark. */
export const mark = (s, c = '') => (marked(s) ? draw(`<svg class="mk ${c}" viewBox="-7 -7 14 14" aria-hidden="true" focusable="false"><use href="#m-${s}"/></svg>`) : null);

/** Everything above once, at the top of the page: the shell puts it there. */
export const sprite = () => draw(`<svg class="defs" width="0" height="0" aria-hidden="true" focusable="false"><defs>
${Object.entries(GLYPHS).map(([k, v]) => `<symbol id="i-${k}" viewBox="0 0 24 24">${v}</symbol>`).join('')}
${Object.entries(SIGNS).map(([k, v]) => `<symbol id="o-${k}" viewBox="0 0 24 24" overflow="visible">${v}</symbol>`).join('')}
${Object.entries(MARKS).map(([k, [d, ink]]) => `<g id="m-${k}"><path class="m-${k}" d="${d}"/>${ink}</g>
<mask id="cut-${k}" maskUnits="userSpaceOnUse" x="-2" y="-2" width="28" height="28"><path fill="#fff" d="M-2-2h28v28H-2z"/><path d="${d}" transform="translate(18.2 18.2) scale(1.15)" fill="#000" stroke="#000" stroke-width="3.4" stroke-linejoin="round"/></mask>`).join('')}
</defs></svg>`);
