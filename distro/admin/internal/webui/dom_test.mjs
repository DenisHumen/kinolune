// SPDX-License-Identifier: MPL-2.0
// Tests of static/js/dom.js; TestPages of webui_test.go runs them with node.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

let screen = [];
globalThis.matchMedia = (q) => ({ matches: screen.includes(q) });
globalThis.document = { createElement: () => ({}) };
const code = readFileSync(new URL('./static/js/dom.js', import.meta.url), 'utf8');
const { isTouch, safeHref } = await import(`data:text/javascript,${encodeURIComponent(code)}`);

test('a link leads to a page', () => {
  for (const v of ['#/home', '/api/v1/files/home/file?path=a:b', 'sub/a:b', 'http://nas.local:8096/web', 'https://[fd00::1]:9090', 'blob:https://nas/1', '']) assert.ok(safeHref(v), v);
});

test('a link never runs code', () => {
  for (const v of ['javascript:alert(1)', 'JaVaScript:alert(1)', ' \tjavascript:alert(1)', 'java\nscript:alert(1)', '\u0001javascript:alert(1)', 'data:text/html,<script>1</script>', 'vbscript:x', 'file:///etc/passwd']) assert.ok(!safeHref(v), JSON.stringify(v));
});

test('a narrow window of a computer is not a phone in the hand, a wide tablet is', () => {
  screen = ['(max-width: 899px)'];
  assert.equal(isTouch(), false);
  screen = ['(hover: none) and (pointer: coarse)'];
  assert.equal(isTouch(), true);
});
