#!/usr/bin/env node
/**
 * `pnpm site:add-origin https://<domain>` -- the ONE command that makes a new public address
 * known to the code (.TECH No Excuses).
 *
 * It edits exactly two lists, which `src/lib/invite.test.ts` holds equal:
 *   - ALSO_SERVED_FROM in src/lib/invite.ts            (what a scanned link may come from)
 *   - ALSO_SERVED_FROM in supabase/functions/delete-account/index.ts   (its CORS allowlist)
 *
 * It writes nothing else and touches no network. Idempotent: running it twice with the same
 * origin changes nothing. After it, the Edge Function must be REDEPLOYED to take effect
 * (`supabase functions deploy delete-account --use-api`, production, so inside the window).
 *
 * Only a bare https origin is accepted -- no path, no trailing slash, no wildcard -- because
 * the value is compared with `===` against the browser's Origin header.
 */
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

// SITE_ADD_ORIGIN_ROOT lets the test run this tool against a temp copy of the two files.
const root = process.env.SITE_ADD_ORIGIN_ROOT ?? join(dirname(fileURLToPath(import.meta.url)), '..');
const FILES = [
  {
    path: 'src/lib/invite.ts',
    re: /(export const ALSO_SERVED_FROM: readonly string\[\] = )\[([^\]]*)\];/,
    make: (head, list) => `${head}[${list}];`,
  },
  {
    path: 'supabase/functions/delete-account/index.ts',
    re: /(const ALSO_SERVED_FROM: string\[\] = )\[([^\]]*)\];/,
    make: (head, list) => `${head}[${list}];`,
  },
];

export function originOf(arg) {
  let url;
  try {
    url = new URL(arg);
  } catch {
    throw new Error(`"${arg}" is not a URL`);
  }
  if (url.protocol !== 'https:') throw new Error('the origin must be https');
  if (url.pathname !== '/' || url.search || url.hash) throw new Error('give the origin only, no path');
  if (url.hostname.includes('*')) throw new Error('no wildcards');
  return url.origin;
}

export function withOrigin(source, spec, origin) {
  const m = spec.re.exec(source);
  if (!m) throw new Error(`could not find ALSO_SERVED_FROM in ${spec.path}`);
  const have = [...m[2].matchAll(/'([^']+)'/g)].map((x) => x[1]);
  if (have.includes(origin)) return source;
  const list = [...have, origin].map((o) => `'${o}'`).join(', ');
  return source.replace(spec.re, spec.make(m[1], list));
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const arg = process.argv[2];
  if (!arg) {
    console.error('usage: pnpm site:add-origin https://<domain>');
    process.exit(2);
  }
  const origin = originOf(arg);
  for (const spec of FILES) {
    const file = join(root, spec.path);
    const before = readFileSync(file, 'utf8');
    const after = withOrigin(before, spec, origin);
    if (after !== before) writeFileSync(file, after);
    console.log(`${after === before ? 'unchanged' : 'updated  '}  ${spec.path}`);
  }
  console.log(`\n${origin} is known to the code. Still to do by hand, in the production window:`);
  console.log('  1. supabase functions deploy delete-account --use-api');
  console.log('  2. pnpm deploy:web   (so the build carrying the list is the one served)');
}
