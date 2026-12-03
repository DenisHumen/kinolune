// SPDX-License-Identifier: MPL-2.0
// Markdown documents that the site renders straight from the repository
// (DOC-004): docs/api/sync-protocol.md stays the single source, the site
// only shows it.
import { defineCollection } from 'astro:content';
import { glob } from 'astro/loaders';

export const collections = {
  apidocs: defineCollection({
    loader: glob({ pattern: 'sync-protocol.md', base: '../api' }),
  }),
};
