// SPDX-License-Identifier: MPL-2.0
// Markdown documents that the site renders straight from the repository
// (DOC-004, SITE-003): docs/api/sync-protocol.md and the user guide in
// docs/user/<lang>/ stay the single source, the site only shows them.
import { defineCollection } from 'astro:content';
import { glob } from 'astro/loaders';

export const collections = {
  apidocs: defineCollection({
    loader: glob({ pattern: 'sync-protocol.md', base: '../api' }),
  }),
  userdocs: defineCollection({
    loader: glob({ pattern: '[a-z][a-z]/[0-9]*.md', base: '../user' }),
  }),
};
