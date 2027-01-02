// SPDX-License-Identifier: MPL-2.0
// The table of routes. A path is the hash without "#/"; ":name" is a part that is a
// parameter, ":tab?" an optional last one. The first match wins: put longer paths first.
//   page     data-page of <main>, for styles and tests     view(main, ctx)  draws the page
//   feature  without it the address leads home             phone: true      only on a phone
// A page registers the actions of its objects (actions.js) when its module is loaded.

import * as home from './home.js';
import * as film from './library-film.js';
import * as library from './library.js';
import * as apps from './apps.js';
import * as catalog from './catalog.js';
import * as compose from './compose.js';
import * as people from './people.js';
import * as person from './person.js';
import * as setup from './setup.js';
import * as tasks from './tasks.js';
import * as node from './node.js';
import * as storage from './storage.js';
import * as archives from './archives.js';
import * as shares from './shares.js';
import * as files from './files.js';
import * as services from './services.js';
import * as network from './network.js';
import * as backups from './backups.js';

export const ROUTES = [
  { path: 'home', page: 'home', view: home.home },
  { path: 'setup/:step?', page: 'setup', feature: 'firstSteps', view: setup.view },
  { path: 'all', page: 'all', phone: true, view: home.everything },
  { path: 'tasks', page: 'tasks', view: tasks.view },
  ...['unknown', 'folders', 'devices', 'trash'].map((tab) => ({ path: `library/${tab}`, page: 'library', feature: 'media', view: (main, ctx) => library.view(main, ctx, tab) })),
  { path: 'library/:id', page: 'library', feature: 'media', view: film.film },
  { path: 'library', page: 'library', feature: 'media', view: library.view },
  { path: 'apps/:id/:tab?', page: 'apps', feature: 'apps', view: apps.app },
  { path: 'apps', page: 'apps', feature: 'apps', view: apps.group },
  { path: 'catalog/:id', page: 'apps', feature: 'apps', view: catalog.one },
  { path: 'catalog', page: 'apps', feature: 'apps', view: catalog.shelf },
  { path: 'build', page: 'apps', feature: 'apps', view: compose.build },
  { path: 'people/:name/:tab?', page: 'people', feature: 'users', view: person.view },
  { path: 'people', page: 'people', feature: 'users', view: people.group },
  { path: 'node/:tab?', page: 'node', view: node.view },
  { path: 'storage/drives', page: 'storage', view: storage.drives },
  { path: 'storage/pool/:name/:tab?', page: 'storage', view: storage.pool },
  { path: 'storage/archive/:name/:tab?', page: 'storage', view: archives.view },
  { path: 'storage/drive/:id/:tab?', page: 'storage', view: storage.drive },
  { path: 'storage', page: 'storage', view: storage.group },
  { path: 'shares/:name/files/:path?', page: 'shares', feature: 'sharing', view: shares.files },
  { path: 'shares/:name/bin/:path?', page: 'shares', feature: 'sharing', view: shares.bin },
  { path: 'shares/:name/:tab?', page: 'shares', feature: 'sharing', view: shares.share },
  { path: 'shares', page: 'shares', feature: 'sharing', view: shares.group },
  { path: 'files/:place/bin/:path?', page: 'files', feature: 'files', view: files.placeBin },
  { path: 'files/:place/at/:path', page: 'files', feature: 'files', view: files.placePage },
  { path: 'files/:place', page: 'files', feature: 'files', view: files.placePage },
  { path: 'files', page: 'files', feature: 'files', view: files.placesPage },
  { path: 'backups/to/:id', page: 'backups', feature: 'backups', view: backups.target },
  { path: 'backups/versions/:pool/:subvolume/:snapshot', page: 'backups', feature: 'backups', view: backups.versions },
  { path: 'backups/versions/:pool/:subvolume', page: 'backups', feature: 'backups', view: backups.versions },
  { path: 'backups/restore', page: 'backups', feature: 'backups', view: (main, ctx) => backups.group(main, ctx, 'restore') },
  { path: 'backups', page: 'backups', feature: 'backups', view: backups.group },
  ...['updates', 'services', 'access', 'notices', 'settings'].map((tab) => ({ path: `services/${tab}`, page: 'services', view: (main, ctx) => services.system(main, ctx, tab) })),
  { path: 'services/:unit/:tab?', page: 'services', view: services.service },
  { path: 'services', page: 'services', view: services.system },
  ...['doors', 'details'].map((tab) => ({ path: `network/${tab}`, page: 'network', view: (main, ctx) => network.network(main, ctx, tab) })),
  { path: 'network/:iface', page: 'network', view: network.iface },
  { path: 'network', page: 'network', view: network.network },
];

/** Old addresses (bookmarks, notices, e2e) → new ones, by the beginning of the path. */
export const REDIRECTS = {
  dashboard: 'home',
  updates: 'node/updates',
  users: 'people',
  'node/users': 'people',
  advanced: 'node/access',
  disks: 'storage',
  system: 'services',
  sharing: 'shares',
};

/** Matches a hash path ("storage/pool/media") → {route, params} or null. */
export function match(path) {
  const segs = path.split('/').filter(Boolean);
  for (const r of ROUTES) {
    const pat = r.path.split('/');
    const params = {};
    let ok = true;
    for (let i = 0; i < Math.max(pat.length, segs.length); i++) {
      const p = pat[i];
      const s = segs[i];
      if (p === undefined) { ok = false; break; }
      if (p.startsWith(':')) {
        const opt = p.endsWith('?');
        const name = p.slice(1, opt ? -1 : undefined);
        if (s === undefined) { if (opt) continue; ok = false; break; }
        try { params[name] = decodeURIComponent(s); } catch { params[name] = s; }
      } else if (p !== s) { ok = false; break; }
    }
    if (ok) return { route: r, params };
  }
  return null;
}
