// SPDX-License-Identifier: MPL-2.0
// Static API reference (DOC-004): turns docs/api/openapi.json into plain data
// for the Astro page at build time. No JavaScript reaches the browser and
// nothing is fetched from a CDN; the spec itself is generated from the server
// code (ADR-0118), so this file only reads it.
import spec from '../../../api/openapi.json';

export { spec };

const METHODS = ['get', 'put', 'post', 'delete', 'patch', 'head', 'options'];

/** Anchor id of a component schema. */
export const schemaId = (name) => `schema-${name}`;

/** Anchor id of an operation (operationId is unique in the spec). */
export const operationId = (op) => `op-${op.operationId}`;

const refName = (ref) => ref.split('/').pop();
const known = new Set(Object.keys(spec.components?.schemas ?? {}));

/**
 * Schema names that the spec references but does not define (a utoipa
 * `#[into_params]` enum without `ToSchema` registration, for example). The
 * page shows them as plain names; the build log lists them.
 */
export function missingSchemas() {
  return [...new Set([...JSON.stringify(spec).matchAll(/"#\/components\/schemas\/([^"]+)"/g)].map((m) => m[1]))]
    .filter((n) => !known.has(n))
    .sort();
}

/**
 * A schema as a short list of text and link parts, e.g. `MediaItem[]`,
 * `string (date-time) | null`, `"hello" | "job.added"`. Links point to the
 * schema anchors on the same page.
 */
export function typeParts(schema) {
  if (!schema || typeof schema !== 'object') return [{ text: 'any' }];
  if (schema.$ref) {
    const name = refName(schema.$ref);
    return known.has(name) ? [{ text: name, href: `#${schemaId(name)}` }] : [{ text: name }];
  }
  if (schema.const !== undefined) return [{ text: JSON.stringify(schema.const) }];
  const union = schema.oneOf ?? schema.anyOf;
  if (union) return join(union.map(typeParts), ' | ');
  if (schema.allOf) {
    const named = schema.allOf.filter((s) => s.$ref);
    return named.length ? join(named.map(typeParts), ' & ') : [{ text: 'object' }];
  }
  if (schema.enum) return [{ text: schema.enum.map((v) => JSON.stringify(v)).join(' | ') }];
  const types = Array.isArray(schema.type) ? schema.type : schema.type ? [schema.type] : [];
  if (!types.length) return [{ text: schema.properties ? 'object' : 'any' }];
  return join(
    types.map((t) => {
      if (t === 'array') return [...typeParts(schema.items), { text: '[]' }];
      if (t === 'object' && schema.additionalProperties && typeof schema.additionalProperties === 'object') {
        return [{ text: 'map<string, ' }, ...typeParts(schema.additionalProperties), { text: '>' }];
      }
      return [{ text: schema.format && t !== 'null' ? `${t} (${schema.format})` : t }];
    }),
    ' | ',
  );
}

function join(lists, sep) {
  const out = [];
  lists.forEach((parts, i) => {
    if (i) out.push({ text: sep });
    out.push(...parts);
  });
  return out;
}

/** Limits and defaults worth showing next to the type. */
export function constraints(schema) {
  if (!schema || schema.$ref) return [];
  const out = [];
  if (schema.default !== undefined) out.push(`default ${JSON.stringify(schema.default)}`);
  if (schema.minimum !== undefined) out.push(`≥ ${schema.minimum}`);
  if (schema.maximum !== undefined) out.push(`≤ ${schema.maximum}`);
  if (schema.minLength !== undefined) out.push(`min length ${schema.minLength}`);
  if (schema.maxLength !== undefined) out.push(`max length ${schema.maxLength}`);
  if (schema.pattern !== undefined) out.push(`pattern ${schema.pattern}`);
  return out;
}

/** Operations grouped by tag, in the order of the spec's `tags`. */
export function operationsByTag() {
  const groups = new Map((spec.tags ?? []).map((t) => [t.name, { ...t, operations: [] }]));
  for (const [path, item] of Object.entries(spec.paths)) {
    for (const method of METHODS) {
      const op = item[method];
      if (!op) continue;
      const tag = op.tags?.[0] ?? 'other';
      if (!groups.has(tag)) groups.set(tag, { name: tag, description: '', operations: [] });
      groups.get(tag).operations.push({
        ...op,
        method,
        path,
        parameters: [...(item.parameters ?? []), ...(op.parameters ?? [])],
        secured: (op.security ?? spec.security ?? []).some((s) => Object.keys(s).length > 0),
        websocket: Boolean(op.responses?.['101']),
      });
    }
  }
  return [...groups.values()].filter((g) => g.operations.length);
}

/** The first JSON-ish media type of a request body or a response. */
export function contentOf(body) {
  const content = body?.content;
  if (!content) return null;
  const type = Object.keys(content).find((t) => t.includes('json')) ?? Object.keys(content)[0];
  return { type, schema: content[type].schema };
}

/** Component schemas, sorted by name, with their properties flattened. */
export function schemas() {
  return Object.entries(spec.components?.schemas ?? {})
    .sort(([a], [b]) => a.localeCompare(b))
    .map(([name, schema]) => ({ name, schema, properties: properties(schema) }));
}

function properties(schema) {
  const required = new Set(schema.required ?? []);
  const own = Object.entries(schema.properties ?? {}).map(([name, s]) => ({
    name,
    schema: s,
    required: required.has(name),
  }));
  // allOf members inline their properties (a $ref member shows as a link).
  for (const part of schema.allOf ?? []) {
    if (!part.$ref) own.push(...properties(part));
  }
  return own;
}

/**
 * Live events of GET /api/v1/events: each `oneOf` member of `ServerEvent`
 * is a payload schema plus a `type` tag.
 */
export function serverEvents() {
  const root = spec.components?.schemas?.ServerEvent;
  if (!root?.oneOf) return [];
  return root.oneOf.map((variant) => {
    const parts = variant.allOf ?? [variant];
    const tag = parts.find((p) => p.properties?.type?.enum)?.properties.type.enum[0] ?? '?';
    const payload = parts.find((p) => p.$ref);
    return {
      type: tag,
      payload: payload ? refName(payload.$ref) : null,
      description: variant.description ?? payload?.description ?? '',
    };
  });
}

/** Inline Markdown of one line of a description: escaped text and `code`. */
export function mdInline(text = '') {
  return String(text)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/\n/g, ' ')
    .replace(/`([^`]+)`/g, '<code>$1</code>');
}

/**
 * Minimal Markdown of the spec's descriptions (they come from Rust doc
 * comments): `code`, paragraphs and soft line breaks. Text is escaped first,
 * so the result is safe for set:html.
 */
export function md(text = '') {
  return String(text)
    .split(/\n{2,}/)
    .map((p) => `<p>${mdInline(p)}</p>`)
    .join('');
}
