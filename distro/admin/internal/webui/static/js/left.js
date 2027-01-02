// SPDX-License-Identifier: MPL-2.0
// Data that a removed container left on a storage, and the containers that work in a folder.
// Tested by left_test.mjs.

/** What of the list `left` belongs to this app of the catalogue and can be taken again, the newest first. */
export const leftOf = (id, { apps, left } = {}) => (left || []).filter((l) => l.catalog === id && !(apps || []).some((a) => a.id === l.id))
  .sort((a, b) => new Date(b.created) - new Date(a.created));

const inside = (a, b) => a === b || a.startsWith(`${b}/`);

/** The names of the containers that were given this folder, one inside it or one around it. */
export const appsIn = (path, { apps } = {}) => (path ? (apps || []).filter((a) => (a.services || []).some((s) => (s.mounts || []).some((m) => m.folder && (inside(m.folder, path) || inside(path, m.folder))))).map((a) => a.title || a.id) : []);
