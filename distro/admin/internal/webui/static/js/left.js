// SPDX-License-Identifier: MPL-2.0
// Data that a removed container left on a storage. Tested by left_test.mjs.

/** What of the list `left` belongs to this app of the catalogue and can be taken again, the newest first. */
export const leftOf = (id, { apps, left } = {}) => (left || []).filter((l) => l.catalog === id && !(apps || []).some((a) => a.id === l.id))
  .sort((a, b) => new Date(b.created) - new Date(a.created));
