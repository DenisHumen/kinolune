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
