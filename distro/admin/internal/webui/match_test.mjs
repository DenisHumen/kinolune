// SPDX-License-Identifier: MPL-2.0
// Tests of static/js/match.js; TestMatch of webui_test.go runs them with node.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

const code = readFileSync(new URL('./static/js/match.js', import.meta.url), 'utf8');
const { best, byEar, few, norm, otherLayouts, rank } = await import(`data:text/javascript,${encodeURIComponent(code)}`);
const fits = (q, name, note, words) => rank(norm(q), name, note, words);

test('the beginning of the name is best, then its words, the note, other words', () => {
  assert.equal(fits('фото', 'Фото семьи'), 0);
  assert.equal(fits('семья', 'Фото семьи'), 1);
  assert.equal(fits('immich', 'Остановить', 'Immich'), 2);
  assert.equal(fits('бэкап', 'Новая копия', '', 'бэкап backup'), 3);
  assert.equal(fits('принтер', 'Фото семьи', '', 'smb'), null);
});
test('another ending is the same word', () => {
  assert.equal(fits('замена диска', 'Заменить диск'), 1);
  assert.equal(fits('общие папки', 'Общая папка'), 1);
  assert.equal(fits('спільні папки', 'Спільна папка'), 1);
  assert.equal(fits('disks', 'Replace a disk'), 1);
});
test('every word has to be found', () => {
  assert.equal(fits('остановить immich', 'Остановить', 'Immich'), 2);
  assert.equal(fits('остановить plex', 'Остановить', 'Immich'), null);
});
test('small words do not count, unless there is nothing else', () => {
  assert.equal(fits('вход через google', 'Устройства', '', 'google вход'), 3);
  assert.equal(fits('sign in with google', 'Devices', '', 'google sign'), 3);
  assert.equal(fits('вход через dropbox', 'Устройства', '', 'google вход'), null);
  assert.equal(fits('the', 'Thermal'), 0);
});
test('marks between letters do not matter', () => {
  assert.equal(fits('pihole', 'Pi-hole'), 0);
  assert.equal(fits('wifi', 'Wi-Fi'), 0);
  assert.equal(fits("пам'ять", 'Пам’ять'), 0);
});
test('a name written by ear', () => {
  for (const [said, name] of [['пихол', 'Pi-hole'], ['пи холе', 'Pi-hole'], ['иммич', 'Immich'], ['некстклауд', 'Nextcloud'], ['джеллифин', 'Jellyfin']]) assert.equal(byEar(norm(said), name), 1, said);
  assert.equal(byEar('фото', 'Phoenix'), null);
  assert.equal(byEar('immich', 'Immich'), null);
});
test('the other layout of the keyboard', () => {
  assert.ok(otherLayouts('вщслук').includes('docker'));
  assert.ok(otherLayouts('lbcr').includes('диск'));
  assert.deepEqual(otherLayouts('123'), []);
});
test('no repeats, and not ten lines of one action', () => {
  const row = (key, r, name = key) => ({ key, r, name });
  assert.deepEqual(best([row('a', 2), row('b', 0), row('a', 1), row('c', null)], 5).map((x) => x.key), ['b', 'a']);
  assert.equal(few([row('a', 0, 'Stop'), row('b', 0, 'Stop'), row('c', 0, 'Stop'), row('d', 0, 'Stop'), row('e', 0, 'Start')]).length, 4);
});
