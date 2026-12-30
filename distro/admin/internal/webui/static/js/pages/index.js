// SPDX-License-Identifier: MPL-2.0
// The route table of the admin (DIST-040). Paths are hash paths without "#/".
// ":name" is a segment parameter, ":tab?" an optional last one. The first
// match wins, so specific paths come before general ones. Page modules own
// their views; the contract is .shots/CONTRACT.md.

import * as node from './node.js';
import * as storage from './storage.js';
import * as archives from './archives.js';
import * as shares from './shares.js';
import * as services from './services.js';
import * as network from './network.js';
import * as backups from './backups.js';

export const ROUTES = [
  { path: 'node/:tab?', page: 'node', view: node.view },
  { path: 'storage/drives', page: 'storage', view: storage.drives },
  { path: 'storage/pool/:name/:tab?', page: 'storage', view: storage.pool },
  { path: 'storage/archive/:name', page: 'storage', view: archives.view },
  { path: 'storage/drive/:id/:tab?', page: 'storage', view: storage.drive },
  { path: 'storage', page: 'storage', view: storage.group },
  { path: 'shares/:name/:tab?', page: 'shares', feature: 'sharing', view: shares.share },
  { path: 'shares', page: 'shares', feature: 'sharing', view: shares.group },
  { path: 'backups/to/:id', page: 'backups', feature: 'backups', view: backups.target },
  { path: 'backups/versions/:pool/:subvolume/:snapshot', page: 'backups', feature: 'backups', view: backups.files },
  { path: 'backups/versions/:pool/:subvolume', page: 'backups', feature: 'backups', view: backups.versions },
  { path: 'backups', page: 'backups', feature: 'backups', view: backups.group },
  { path: 'services/:unit/:tab?', page: 'services', view: services.service },
  { path: 'services', page: 'services', view: services.group },
  { path: 'network/:iface/:tab?', page: 'network', view: network.iface },
  { path: 'network', page: 'network', view: network.group },
];

/** Old hashes of the first admin (bookmarks, e2e) → new ones. */
export const REDIRECTS = {
  dashboard: 'node',
  updates: 'node/updates',
  users: 'node/users',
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
