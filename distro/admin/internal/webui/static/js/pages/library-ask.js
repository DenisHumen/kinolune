// SPDX-License-Identifier: MPL-2.0
// Asks the media server for the tabs of the library. It says what is wrong in an English sentence
// without a code, so the words for a person are chosen by the status of the answer.

import { ApiError } from '../api.js';
import { has, t } from '../ui.js';

export const MEDIA = '/api/v1/media';

/** ask(() => post(…), { 409: t('…') }): the error that comes out is ready to be shown. */
export async function ask(fn, words = {}) {
  try { return await fn(); } catch (e) {
    // 401 is the matter of the shell; no connection and a silent media server have words already.
    if (!(e instanceof ApiError) || e.status === 401 || has(`err.${e.code}`)) throw e;
    throw Object.assign(new Error(words[e.status] || t('library.err_other')), { status: e.status });
  }
}
