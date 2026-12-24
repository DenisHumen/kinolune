// SPDX-License-Identifier: MPL-2.0
// Logo v2 (DSN-027) is history, replaced by v3 (DSN-058). Its sources still build:
// `npm test` in design/. The files of the systems are tested in brand-export.test.mjs.

import assert from 'node:assert/strict';
import { test } from 'node:test';
import { CURRENT, exportAll } from '../brand-build-v2.mjs';

test('v2 can still be exported (the glass crescent, 2026-12-02)', async () => {
  assert.equal(CURRENT, 'glass-crescent');
  assert.ok((await exportAll(CURRENT, '/x')).size > 100);
});
