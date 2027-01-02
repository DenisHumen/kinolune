// SPDX-License-Identifier: MPL-2.0
// What a person with one disk and a phone meets on the pages; TestPages of webui_test.go runs them with node.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

const read = (name) => readFileSync(new URL(`./static/${name}`, import.meta.url), 'utf8');
const { nextVersion } = await import(`data:text/javascript,${encodeURIComponent(read('js/i18n.js'))}`);

test('a new build of the release that runs is told apart from it', () => {
  assert.equal(nextVersion('0.1.0+45.20261218.1', '0.1.0+45.20270102.1'), '0.1.0 (45.20270102.1)');
  assert.equal(nextVersion('0.1.0+45.20261218.1', '0.2.0+45.20270102.1'), '0.2.0');
  assert.equal(nextVersion(undefined, '0.2.0+45.20270102.1'), '0.2.0');
  assert.equal(nextVersion('0.1.0+45.20261218.1', undefined), '');
});

test('a row of filters keeps its hidden words inside', () => {
  assert.match(read('css/kit.css'), /\.chips \{ position: relative;[^}]*overflow-x: auto/);
});

test('a phone shows that an update is waiting', () => {
  assert.doesNotMatch(read('css/home.css'), /li\.soft \{ display: none/);
  assert.match(read('css/kit.css'), /\.also li:nth-child\(n \+ 2\):not\(\.soft\) \{ display: none/);
});

test('a phone is not asked to photograph its own screen', () => {
  const code = read('js/pages/home-jobs.js').split('export function codeOf(net)')[1].split('\n}')[0];
  assert.ok(code.includes('isTouch()') && code.includes('href: net.app_page'));
  for (const page of ['home-jobs', 'setup', 'library-devices']) assert.ok(!read(`js/pages/${page}.js`).includes("h('div.qrs', qrOf(net.qr), h("), page);
});

test('the folder for films is called by its own name', () => {
  for (const lang of ['ru', 'en', 'uk']) {
    const words = JSON.parse(readFileSync(new URL(`../../../i18n/${lang}.json`, import.meta.url), 'utf8'));
    for (const key of ['library.add_hint', 'library.empty_text', 'first.text']) assert.ok(words[key].includes('{folder}'), `${lang} ${key}`);
  }
});

test('a copy is never sent to a cloud unasked, and the disk comes first', () => {
  const page = read('js/pages/backup-new.js');
  assert.ok(!/to = [^;]*'s3'/.test(page));
  const where = page.split('const where = () =>')[1];
  assert.ok(where.indexOf("t('bk.wait_disk')") < where.indexOf("'kind-sftp'"));
});

test('the names of the columns of people stand on one line', () => {
  assert.match(read('css/home.css'), /\.people-list thead th button \{ margin-bottom: -7px/);
});

test('a full storage of the system names itself, and a disk it cannot take is not offered', async () => {
  const code = read('js/notices.js').split("case 'space_full': {")[1].split("case 'scrub_errors'")[0].trim().replace(/\}$/, '');
  const words = new Function('p', 's', 't', 'bytes', 'percent', 'fill', 'h', 'isMediaPath', 'poolTitle', code);
  const say = (path, apps = []) => words({ path, percent: '97', free_bytes: '1' }, { data: (k) => (k === 'apps' ? { apps } : {}) }, (k, v) => [k, v?.name].filter(Boolean).join(' '), String, String, (x) => [x], (_, x) => x, () => false, (x) => `T ${x}`);
  assert.deepEqual(say('/var'), { title: ['node.n_system_space_title'], body: 'node.n_system_space_bare', link: null });
  assert.deepEqual(say('/var', [{}]), { title: ['node.n_system_space_title'], body: 'node.n_system_space_text', link: '#/apps' });
  assert.deepEqual(say('/var/srv/pools/tank').title, ['node.n_pool_space_title T tank']);
  assert.match(read('js/pages/storage-pool.js'), /free\(\)\.length && !add\.why/);
});

/** A function of a page alone, with what it asks for given by the test. */
const alone = (page, name, given) => {
  const code = `function ${name}(${read(page).split(`function ${name}(`)[1].split('\n}\n')[0]}\n}`;
  return new Function(...Object.keys(given), `${code}\nreturn ${name};`)(...Object.values(given));
};
const said = (k, v) => [k, ...Object.values(v || {})].join(' ');

test('a folder has a copy only when one was made', () => {
  const lead = alone('js/pages/backups.js', 'leadOf', { t: said, sourceWord: (s) => s, levels: { backup: (b) => (b.status.error ? 'bad' : 'ok') }, apps: () => [] });
  const made = { sources: ['media/photos'], status: { success: '2027-01-02T10:00:00Z' } };
  assert.equal(lead([], ['media/photos']), 'bk.lead_none');
  assert.equal(lead([{ sources: ['media/photos'], status: {} }], []), 'bk.lead_waits media/photos');
  assert.equal(lead([made, { sources: ['media/shares', 'media/media'], status: {} }], []), 'bk.lead_waits media/shares');
  assert.equal(lead([made], ['media/shares']), 'bk.lead_bare media/shares');
  assert.equal(lead([made, { sources: ['media/photos'], status: { error: 'network' } }], []), 'bk.lead_bad');
  assert.equal(lead([made, { sources: ['media/photos'], status: {} }], ['media/media']), 'bk.lead_ok');
});

test('a restart says who is watching, in words', () => {
  const line = alone('js/pages/server-power.js', 'workLine', { t: said, h: (_, ...x) => x.flat().filter(Boolean).join(''), who: String });
  assert.equal(line({ who: 'alpha-media', why: 'playback' }), 'power.inhibit_watching');
  assert.equal(line({ who: 'alpha-media', why: 'recording' }), 'power.inhibit_recording');
  assert.equal(line({ who: 'kinolune-storage', why: 'Films: checking' }), 'power.inhibit_checking Films');
  assert.equal(line({ who: 'firmware', why: 'Writing firmware' }), 'firmware Writing firmware');
});

test('a failed copy says why in words, and the programs speak only in the details', () => {
  const code = read('js/notices.js');
  for (const c of ['backup_failed', 'backup_check_failed', 'restore_failed']) assert.ok(code.includes(`body: withReason(t('notice.${c}.text'), p), details: p.error`), c);
  for (const c of ['archive_failed', 'snapshot_failed']) assert.ok(code.includes(`body: withReason(t('notice.${c}.text'), p, ownReason), details: p.error`), c);
  for (const lang of ['ru', 'en', 'uk']) {
    const words = JSON.parse(readFileSync(new URL(`../../../i18n/${lang}.json`, import.meta.url), 'utf8'));
    for (const [k, v] of Object.entries(words)) if (k.startsWith('notice.')) assert.ok(!v.includes('{error}'), `${lang} ${k}`);
  }
});

test('only a disk that can be used is called free, and one of an old RAID can be erased', () => {
  const at = read('js/case.js').indexOf('export function looseKind');
  assert.ok(at > 0);
  const store = { data: () => ({ disks: [{ id: 'new' }] }) };
  const looseKind = alone('js/case.js', 'looseKind', { store });
  const old = { id: 'old', blocks: [{ usage: 'raid', fs_type: 'linux_raid_member' }] };
  const stick = { id: 'stick', removable: true, blocks: [{ fs_type: 'iso9660' }, { fs_type: 'vfat' }] };
  const usb = { id: 'usb', removable: true, blocks: [{ fs_type: 'exfat' }] };
  assert.deepEqual([{ id: 'new' }, old, stick, usb].map(looseKind), ['free', 'old', 'stick', 'other']);
  const other = (data) => alone('js/case.js', 'looseKind', { store: { data: () => data } })(old);
  assert.deepEqual([other(undefined), other({ disks: null }), other({ disks: [] })], ['free', 'old', 'old']); // not read yet; none is free
  const why = alone('js/pages/disk-actions.js', 'keptWhy', { t: said, looseKind, listed: (d) => d.id === 'new' });
  assert.deepEqual([{ id: 'new' }, old, stick, usb].map((d) => why(d)), [undefined, undefined, 'disk.no_stick', 'disk.no_removable']);
  assert.equal(why(old, true), 'disk.no_used');
  assert.equal(why({ id: 'sys', system: true, blocks: [] }), 'disk.no_used');
  for (const page of ['js/tree.js', 'js/pages/home.js']) assert.ok(!read(page).includes("t('case.free_short')"), page);
});
