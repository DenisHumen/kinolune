// SPDX-License-Identifier: MPL-2.0
// What the web control can name, find, draw and lead to. An object is a ref, "kind/id": "pool/media",
// "disk/WDC-1", "container/immich". The tree, tables, menus, notices and the right click all speak refs.
//
//   define(kind, { list(), id(item), name(item), href(id), sign })   a page module may add a kind of its own
//   find(ref)     the object as the API gave it, or null when it is not there (yet)
//   nameOf(ref)   its name for a person        signOf(ref)   its sign in icons.js
//   hrefOf(ref)   '#/storage/pool/media'       levelOf(ref)  its mark from health.js: ok, warn, bad, off, busy, unknown
//   refAt(path)   the ref of an address, for "the page of this object"

import { store } from './store.js';
import { t } from './i18n.js';
import { driveName, shareTitle, sourceWord, svcTitle } from './words.js';

const kinds = new Map();
export const define = (kind, def) => { kinds.set(kind, { sign: () => kind, ...def }); };
/** "versions/media/photos" → ['versions', 'media/photos'] */
export const parse = (ref) => { const i = ref.indexOf('/'); return [ref.slice(0, i), ref.slice(i + 1)]; };

export function find(ref) {
  const [kind, id] = parse(ref);
  const k = kinds.get(kind);
  return k?.list().find((x) => k.id(x) === id) ?? null;
}
export function nameOf(ref) {
  const [kind, id] = parse(ref);
  const x = find(ref);
  return x ? kinds.get(kind).name(x) : id;
}
export const signOf = (ref) => { const [kind, id] = parse(ref); return kinds.get(kind)?.sign(find(ref), id) ?? 'system'; };
export const hrefOf = (ref) => { const [kind, id] = parse(ref); return kinds.get(kind)?.href(id) ?? '#/home'; };
export const levelOf = (ref) => store.health.marks[ref] || 'ok';
/** Every ref of a kind, in the order of the API. */
export const refs = (kind) => kinds.get(kind).list().map((x) => `${kind}/${kinds.get(kind).id(x)}`);

const enc = encodeURIComponent;
const data = (key, part) => store.data(key)?.[part] || [];
const one = (name, sign, href) => ({ list: () => [{}], id: () => 'all', name, sign: () => sign, href: () => href });

/** The name of the server; before anything is read, the one the sign-in page knows. */
export const hostname = () => store.data('system')?.hostname || store.host || 'Kinolune OS';

define('datacenter', one(() => t('tree.datacenter'), 'datacenter', '#/home'));
define('server', one(hostname, 'server', '#/node'));
define('library', one(() => t('tree.library'), 'library', '#/library'));
define('network', one(() => t('tree.network'), 'network', '#/network'));
define('system', one(() => t('tree.system'), 'system', '#/services'));
define('pool', { list: () => data('storage', 'pools'), id: (p) => p.name, name: (p) => p.title || p.name, href: (id) => `#/storage/pool/${enc(id)}` });
define('archive', { list: () => data('storage', 'archives'), id: (p) => p.name, name: (p) => p.title || p.name, sign: () => 'pool', href: (id) => `#/storage/archive/${enc(id)}` });
define('disk', { list: () => data('disks', 'drives'), id: (d) => d.id, name: (d) => (d.bay ? t('disk.numbered', { n: d.bay }) : driveName(d)), href: (id) => `#/storage/drive/${enc(id)}` });
define('share', { list: () => data('sharing', 'shares'), id: (s) => s.name, name: (s) => shareTitle(s.name), sign: () => 'folder', href: (id) => `#/shares/${enc(id)}` });
define('container', { list: () => data('apps', 'apps'), id: (a) => a.id, name: (a) => a.title || a.id, href: (id) => `#/apps/${enc(id)}` });
define('service', { list: () => data('services', 'services'), id: (u) => u.name, name: (u) => svcTitle(u.name), sign: () => 'system', href: (id) => `#/services/${enc(id)}` });
define('device', { list: () => data('network', 'devices'), id: (d) => d.interface, name: (d) => d.interface, sign: () => 'network', href: (id) => `#/network/${enc(id)}` });
define('backup', { list: () => data('backups', 'targets'), id: (b) => b.id, name: (b) => b.name, href: (id) => `#/backups/to/${enc(id)}` });
define('versions', {
  list: () => data('snapshots', 'subvolumes'), id: (s) => `${s.pool}/${s.subvolume}`, name: (s) => sourceWord(`${s.pool}/${s.subvolume}`), sign: () => 'backup',
  href: (id) => `#/backups/versions/${id.split('/').map(enc).join('/')}`,
});
define('person', { list: () => data('users', 'users'), id: (p) => p.name, name: (p) => p.full_name || p.name, href: (id) => `#/people/${enc(id)}` });

/** The lists of the tree: 'group/pools' and so on. */
const GROUPS = {
  pools: ['pool', () => t('tree.pools'), '#/storage'], shares: ['folder', () => t('tree.shares'), '#/shares'], containers: ['container', () => t('tree.containers'), '#/apps'],
  backups: ['backup', () => t('tree.backups'), '#/backups'], people: ['person', () => t('tree.people'), '#/people'],
};
define('group', { list: () => Object.keys(GROUPS), id: (g) => g, name: (g) => GROUPS[g][1](), sign: (x, id) => GROUPS[id]?.[0], href: (id) => GROUPS[id]?.[2] });

/** The ref of the page at a hash path, or null for lists and pages without an object. */
export function refAt(path) {
  const s = path.split('/').map((x) => { try { return decodeURIComponent(x); } catch { return x; } });
  const by = {
    'storage/pool': `pool/${s[2]}`, 'storage/archive': `archive/${s[2]}`, 'storage/drive': `disk/${s[2]}`,
    'backups/to': `backup/${s[2]}`, 'backups/versions': `versions/${s[2]}/${s[3]}`,
  }[`${s[0]}/${s[1]}`];
  if (by) return by;
  // A film or a show by its number; the tabs of the library are words.
  if (s[0] === 'library' && /^[mse]\d+$/.test(s[1] || '')) return `film/${s[1]}`;
  // Tabs of the system and of the network are not their children (units have a dot, ports are never called so).
  if ((s[0] === 'services' && ['updates', 'services', 'access', 'notices', 'settings'].includes(s[1])) || (s[0] === 'network' && ['doors', 'details'].includes(s[1]))) s.length = 1;
  if (s[1]) return { shares: `share/${s[1]}`, apps: `container/${s[1]}`, services: `service/${s[1]}`, network: `device/${s[1]}`, people: `person/${s[1]}`, node: 'server/all', library: 'library/all' }[s[0]] || null;
  return { home: 'datacenter/all', node: 'server/all', library: 'library/all', network: 'network/all', services: 'system/all' }[s[0]] || null;
}
