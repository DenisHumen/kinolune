// SPDX-License-Identifier: MPL-2.0
// Tests of static/js/left.js; TestPages of webui_test.go runs them with node.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

const read = (name) => readFileSync(new URL(`./static/js/${name}`, import.meta.url), 'utf8');
const { appsIn, leftOf } = await import(`data:text/javascript,${encodeURIComponent(read('left.js'))}`);
const l = (id, catalog, created) => ({ id, catalog, created });

test('data of the same app is found, the newest first', () => {
  const left = [l('immich', 'immich', '2026-10-01T00:00:00Z'), l('kavita', 'kavita', '2026-12-01T00:00:00Z'), l('immich-2', 'immich', '2026-12-20T00:00:00Z'), l('my', undefined, '2026-12-21T00:00:00Z')];
  assert.deepEqual(leftOf('immich', { apps: [], left }).map((x) => x.id), ['immich-2', 'immich']);
});

test('data whose name a container has now cannot be taken', () => {
  assert.deepEqual(leftOf('immich', { apps: [{ id: 'immich' }], left: [l('immich', 'immich', '2026-10-01T00:00:00Z')] }), []);
});

test('nothing is left, or nothing is known', () => {
  assert.deepEqual(leftOf('immich', { apps: [], left: [] }), []);
  assert.deepEqual(leftOf('immich', undefined), []);
});

test('the window "Install" asks about it first', () => {
  const install = read('pages/catalog.js').split('export async function install(e)')[1];
  assert.ok(install.indexOf('leftOf(') > 0 && install.indexOf('leftOf(') < install.indexOf("t('cat.install_q'"));
});

test('the containers that work in a folder are named before it goes', () => {
  const app = (title, folder) => ({ id: title, title, services: [{ mounts: [{ target: '/config' }, { folder, target: '/data' }] }] });
  const apps = [app('Immich', '/p/shares/photos'), app('Kavita', '/p/shares/photos/books'), app('Files', '/p/shares'), app('Other', '/p/shares/photos2')];
  assert.deepEqual(appsIn('/p/shares/photos', { apps }), ['Immich', 'Kavita', 'Files']);
  assert.deepEqual(appsIn(undefined, { apps }), []);
  assert.deepEqual(appsIn('/p/shares/photos', {}), []);
});

test('the window "Remove the folder" says it', () => assert.match(read('pages/folders.js').split('async function removeFolder')[1].split('\n}\n')[0], /appsIn\(/));
