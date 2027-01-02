// SPDX-License-Identifier: MPL-2.0
// Tests of static/js/store.js; TestPages of webui_test.go runs them with node.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { mock, test } from 'node:test';

const asked = [];
const answers = {};
globalThis.fakeGet = async (path) => { asked.push(path); return answers[path] || {}; };
globalThis.document = { hidden: false, addEventListener() {} };
const url = (code) => `data:text/javascript,${encodeURIComponent(code)}`;
const read = (name) => readFileSync(new URL(`./static/js/${name}`, import.meta.url), 'utf8');
const api = url('export class ApiError extends Error {}\nexport const get = globalThis.fakeGet;');
const { store } = await import(url(read('store.js').replace("'./api.js'", `'${api}'`).replace("'./health.js'", `'${url(read('health.js')).replaceAll("'", '%27')}'`)));

const features = { sharing: true, backups: true, users: true, apps: true, files: true };
// Each answer to these starts a helper process on the server.
const HELPED = ['storage', 'sharing', 'backups', 'snapshots', 'users', 'apps', 'files'].map((x) => `/api/v1/${x}`);
const FRAME = ['system', 'notices', 'services', 'disks', 'storage', 'network', 'sharing', 'backups', 'snapshots', 'apps', 'users', 'places', 'update'];

/** Lets s seconds pass and returns what was asked meanwhile. */
async function pass(s) {
  asked.length = 0;
  for (let i = 0; i < s; i++) {
    mock.timers.tick(1000);
    for (let n = 0; n < 20; n++) await Promise.resolve();
  }
  return (path) => asked.filter((x) => (path ? x === path : HELPED.includes(x))).length;
}

async function begin(t) {
  mock.timers.enable({ apis: ['setTimeout', 'Date'], now: 1e12 });
  t.after(() => { store.stop(); mock.timers.reset(); for (const k of Object.keys(answers)) delete answers[k]; });
  store.start(features);
  store.subscribe(FRAME, () => {}, { frame: true });
  await pass(1);
}

test('an open page that shows none of it asks the helpers seldom', async (t) => {
  await begin(t);
  const n = await pass(60);
  assert.ok(n() <= 12, `${n()} helper questions in a minute`);
  assert.ok(n('/api/v1/notices') >= 5, 'what costs nothing is asked as before');
});

test('the page that shows a source gets it as often as before', async (t) => {
  await begin(t);
  await pass(20);
  asked.length = 0;
  const stop = store.subscribe(['storage'], () => {});
  assert.deepEqual(asked, ['/api/v1/storage'], 'old data is read again at once');
  assert.ok((await pass(60))('/api/v1/storage') >= 5);
  stop();
  await pass(15);
  assert.ok((await pass(60))('/api/v1/storage') <= 2, 'the page is closed');
});

test('what runs is followed closely on every page', async (t) => {
  answers['/api/v1/apps'] = { apps: [{ id: 'a', phase: 'pulling' }] };
  await begin(t);
  assert.ok((await pass(60))('/api/v1/apps') >= 15);
});

test('the work on a storage is shown on every page as often as before', async (t) => {
  answers['/api/v1/storage'] = { pools: [{ name: 'media', health: { rebuild: 0.4 } }] };
  await begin(t);
  assert.ok((await pass(60))('/api/v1/storage') >= 5);
  answers['/api/v1/storage'] = { pools: [{ name: 'media', health: { rebuild: -1 } }] };
  await pass(15);
  assert.ok((await pass(60))('/api/v1/storage') <= 2, 'the work is over');
});
