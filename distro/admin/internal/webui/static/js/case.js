// SPDX-License-Identifier: MPL-2.0
// The server opened up: its disks in their storages at the left, its containers at the right.
// Used by the home page, the datacenter, the server and the head of a storage.

import { createItems } from './actions.js';
import { art, withMark } from './art.js';
import { button, linkButton } from './controls.js';
import { h } from './dom.js';
import { bytes, t, tn } from './i18n.js';
import { obj } from './icons.js';
import { driveByDevice } from './notices.js';
import { find, hrefOf, levelOf, nameOf, refs } from './objects.js';
import { store } from './store.js';
import { driveName, driveWord } from './words.js';

/** What people can read on the label of a disk: the last four characters of its number. */
export const tailOf = (d) => String(d?.serial || d?.id || '').replace(/[^a-z0-9]/gi, '').slice(-4).toUpperCase();
/** On its picture: the number of its bay (DIST-070), or the end of its own number. */
export const labelOf = (d) => (d?.bay ? String(d.bay) : tailOf(d));
export const diskKind = (d) => (d?.bus === 'usb' || d?.removable ? 'usb' : d?.rotation_rpm > 0 ? 'hdd' : 'ssd');

/** The glyph on a box: by its app of the catalog, then by nothing. */
const GLYPHS = { immich: 'photo', nextcloud: 'share', paperless: 'doc', syncthing: 'refresh', qbittorrent: 'download', freshrss: 'rss', kavita: 'book', mealie: 'utensils', forgejo: 'terminal', 'uptime-kuma': 'pulse' };
export const appGlyph = (a) => GLYPHS[a?.catalog] || 'terminal';
export const appLevel = (a) => levelOf(`container/${a.id}`);

/** A disk of a storage in its place: { ref, drive } or { missing }. */
export function membersOf(ref) {
  const x = find(ref);
  if (!x) return [];
  const list = ref.startsWith('archive/') ? x.disks || [] : x.health?.members || [];
  return list.map((m) => {
    const drive = driveByDevice(store.data('disks'), m.device);
    return { member: m, drive, ref: drive ? `disk/${drive.id}` : null };
  });
}
/** Disks that are in no storage and do not hold the system. */
const taken = () => new Set([...refs('pool'), ...refs('archive')].flatMap((r) => membersOf(r).map((m) => m.ref)));
export function freeDisks() {
  const used = taken();
  return (store.data('disks')?.drives || []).filter((d) => !d.system && !used.has(`disk/${d.id}`)).map((d) => `disk/${d.id}`);
}
/**
 * What a disk outside the storages is (BUG-972): free, old (part of a RAID or LVM of another computer), stick
 * (the installer is on it) or other. Free is what the server says; until it answers, every one of them.
 */
export function looseKind(d) {
  const st = store.data('storage');
  if (!st || d.erase?.state === 'running' || (st.disks || []).some((c) => c.id === d.id)) return 'free';
  if ((d.blocks || []).some((b) => b.fs_type === 'iso9660')) return 'stick';
  return (d.blocks || []).some((b) => b.usage === 'raid') ? 'old' : 'other';
}
/** The same in a few words: short for a row, long for a title. */
export const looseWord = (d, short = false) => ({
  free: t(short ? 'case.free_short' : 'case.free'), old: t(short ? 'case.old_short' : 'case.old'), stick: t(short ? 'case.stick_short' : 'case.stick'), other: t(short ? 'case.other_short' : 'case.other'),
}[looseKind(d)]);
/** The disks of the system; one that keeps a storage too stands there (DIST-077). */
export function systemDisks() {
  const used = taken();
  return (store.data('disks')?.drives || []).filter((d) => d.system).map((d) => `disk/${d.id}`).filter((r) => !used.has(r));
}

/** One disk as a link. small: a plate, for more than eight. used: how full its storage is, 0..1. */
export function bay(ref, { used = 0, small = false } = {}) {
  const d = find(ref);
  const level = levelOf(ref);
  const word = [d?.bay ? t('disk.bay_n', { n: d.bay }) : '', driveName(d), d && bytes(d.size), driveWord(d)].filter(Boolean).join(', ');
  const picture = small ? art.plate({ s: level, label: labelOf(d).slice(-3), kind: diskKind(d) }) : art.disk({ used, s: level, label: labelOf(d), kind: diskKind(d) });
  return h('a.bay', { href: hrefOf(ref), 'data-obj': ref, 'aria-label': word, title: small ? word : null }, withMark(picture, level));
}
/** The place of a disk that is gone: the mark of its storage is on it. */
const gap = (ref, small) => h('a.bay', { href: hrefOf(ref), 'aria-label': t('case.disk_gone') }, withMark(small ? art.plate({ s: 'off' }) : art.slot(), levelOf(ref)));

const sizeWords = (x) => (x.size ? t('case.used_of', { used: bytes(x.size - (x.free || 0), { zero: true }), total: bytes(x.size) }) : t('pool.not_mounted'));
/** A storage is one niche round its disks. */
export function niche(ref, { small = false, cap = true } = {}) {
  const x = find(ref);
  const list = membersOf(ref);
  const used = x?.size ? 1 - (x.free || 0) / x.size : 0;
  return h(`div.niche.n${small ? 'x' : Math.min(list.length || 1, 8)}`, { 'data-obj': ref },
    h('div.row', list.length ? list.map((m) => (m.ref ? bay(m.ref, { used, small }) : gap(ref, small))) : gap(ref, small)),
    cap ? h('a.cap', { href: hrefOf(ref) }, h('b', nameOf(ref)), h('span', sizeWords(x || {}))) : null);
}
const loose = (ref, word) => h('div.niche.n1', { 'data-obj': ref }, h('div.row', bay(ref)), h('a.cap', { href: hrefOf(ref) }, h('b', word), h('span', bytes(find(ref).size))));
/** Among many disks those without a storage stand together. */
const looseAll = (list, one, many) => (list.length ? h('div.niche.nx', h('div.row', list.map((r) => bay(r, { small: true }))),
  h('a.cap', { href: list.length > 1 ? '#/storage' : hrefOf(list[0]) }, h('b', list.length > 1 ? many : one), h('span', list.length > 1 ? tn('case.disks', list.length) : bytes(find(list[0]).size)))) : null);

const box = (ref) => {
  const level = levelOf(ref);
  return h('li', { 'data-obj': ref, class: level === 'bad' ? 'sick' : null }, h('a', { href: hrefOf(ref) }, withMark(art.container(appGlyph(find(ref)), level), level), h('span', nameOf(ref)),
    level === 'ok' ? null : h('span.vh', `, ${t(level === 'bad' ? 'mark.bad' : level === 'busy' ? 'mark.busy' : 'mark.off')}`)));
};
/** "Create" has a line for a new container: then the case has an empty place for it. */
const installer = () => createItems().find((x) => x.id === 'container' && !x.why);
function boxes() {
  const s = store.get('apps');
  if (s.status === 'off') return null;
  const add = s.status === 'ok' ? installer() : null;
  const list = refs('container');
  if (!list.length && s.status === 'loading') return h('div.noapps.ghosts', h('i.g3'));
  if (!list.length) {
    return h('div.noapps', art.container('home', 'off'), h('div', h('b', s.status === 'error' ? t('case.apps_unread') : t('case.no_apps')), s.status === 'ok' ? h('small', t('case.no_apps_text')) : null,
      add ? button({ label: t('cat.install'), small: true, onClick: () => add.run() }) : null));
  }
  // Six boxes at most, the sick ones first: they are never among "more".
  const many = list.length > 6;
  const order = [...list].sort((a, b) => (levelOf(b) === 'bad') - (levelOf(a) === 'bad'));
  const shown = many ? order.slice(0, 5) : order;
  return h('ul.boxes', { 'aria-label': t('tree.containers') }, shown.map(box),
    many ? h('li', h('a', { href: '#/apps' }, h('span.thing.rest', String(list.length - 5)), h('span', t('case.more', { n: list.length - 5 })))) : add && list.length < 6 ? h('li', h('button.quiet', { type: 'button', 'aria-haspopup': 'dialog', onclick: () => add.run() }, h('span.thing', art.box()), h('span', t('cat.install')))) : null);
}

/** What stands in the place of the disks when there is none to draw: still reading, no answer, or really none. */
function noDisks() {
  const st = ['disks', 'storage'].map((k) => store.get(k).status);
  if (st.includes('loading')) return h('div.noapps.ghosts', h('i.g3'));
  const unread = st.includes('error');
  return h('div.noapps', h('div', h('b', unread ? t('case.disks_unread') : t('case.no_disks')), h('small', unread ? t('case.disks_unread_text') : t('case.no_disks_text')),
    linkButton({ label: t('tree.pools'), href: '#/storage', small: true })));
}

/** caseOf({ header, stale }) → the open case. header: nodes of its first line, or nothing. */
export function caseOf({ header, stale = false } = {}) {
  const pools = [...refs('pool'), ...refs('archive')];
  const free = freeDisks();
  const spare = (r) => looseKind(find(r)) === 'free';
  const sys = systemDisks();
  const count = pools.reduce((n, r) => n + Math.max(1, membersOf(r).length), 0) + free.length + sys.length;
  const small = count > 8;
  const bays = count > 24
    ? [...pools.map((r) => h('a.cap.line', { href: hrefOf(r) }, obj('pool', levelOf(r), 'x24'), h('b', nameOf(r)), h('span', `${tn('case.disks', membersOf(r).length)}, ${sizeWords(find(r))}`)))]
    : [...pools.map((r) => niche(r, { small })), ...(small
      ? [looseAll(free.filter(spare), t('case.free'), t('case.free_all')), looseAll(free.filter((r) => !spare(r)), t('case.other'), t('case.other_all')), looseAll(sys, t('case.system'), t('case.system_all'))]
      : [...free.map((r) => loose(r, looseWord(find(r)))), ...sys.map((r) => loose(r, t('case.system')))])];
  // Too wide to stand beside the containers: then they go under the disks.
  const wide = count > 24 || count > 6 || pools.length + free.length + sys.length > 4;
  const nothing = !pools.length && !free.length;
  return h(`section.case.edge${stale ? '.stale' : ''}${wide ? '.many' : ''}`, { 'aria-label': t('case.label', { name: nameOf('server/all') }), 'data-obj': 'server/all' }, header ? h('header', header) : null,
    h('div.inside', h('div.bays', bays, nothing ? noDisks() : null), boxes()));
}
