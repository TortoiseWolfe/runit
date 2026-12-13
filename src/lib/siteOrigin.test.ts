import { execFileSync } from 'node:child_process';
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';

import { ALSO_SERVED_FROM, acceptedOrigins, codeFromScan } from './invite';

const root = join(__dirname, '../..');
const TOOL = join(root, 'tools/site-add-origin.mjs');
const FILES = ['src/lib/invite.ts', 'supabase/functions/delete-account/index.ts'];

const denoSource = readFileSync(join(root, FILES[1]!), 'utf8');
const inviteSource = readFileSync(join(root, FILES[0]!), 'utf8');

const listIn = (src: string, re: RegExp): string[] => {
  const m = re.exec(src);
  if (!m) throw new Error('list not found');
  return [...m[1]!.matchAll(/'([^']+)'/g)].map((x) => x[1]!);
};

const DENO_RE = /const ALSO_SERVED_FROM: string\[\] = \[([^\]]*)\];/;
const TS_RE = /export const ALSO_SERVED_FROM: readonly string\[\] = \[([^\]]*)\];/;

/** A temp copy of the two files the tool edits, so the real ones are never touched. */
function sandbox(): string {
  const dir = mkdtempSync(join(tmpdir(), 'site-origin-'));
  for (const f of FILES) {
    mkdirSync(dirname(join(dir, f)), { recursive: true });
    copyFileSync(join(root, f), join(dir, f));
  }
  return dir;
}
const run = (dir: string, arg: string) =>
  execFileSync('node', [TOOL, arg], {
    env: { ...process.env, SITE_ADD_ORIGIN_ROOT: dir },
    encoding: 'utf8',
    stdio: 'pipe',
  });

describe('the public address is one setting', () => {
  it('the account-deletion CORS allowlist holds exactly the origins the app accepts', () => {
    // Same shape as tokens.test.ts re-parsing theme.css: Deno cannot import this module, so
    // the second copy is read out of its source and compared.
    expect(listIn(denoSource, DENO_RE)).toEqual([...ALSO_SERVED_FROM]);
    expect(listIn(inviteSource, TS_RE)).toEqual([...ALSO_SERVED_FROM]);
  });

  it('every address listed is a bare https origin', () => {
    for (const o of ALSO_SERVED_FROM) {
      expect(o.startsWith('https://')).toBe(true);
      expect(new URL(o).origin).toBe(o);
    }
  });

  it('a scan of a link on an added host is accepted, and one on a stranger is not', () => {
    const added = 'https://runit-demo.example';
    expect(codeFromScan(`${added}/i/HOUSE7`, acceptedOrigins([], [added]))).toBe('HOUSE7');
    expect(codeFromScan('https://stranger.example/i/HOUSE7', acceptedOrigins([], [added]))).toBeNull();
  });

  describe('pnpm site:add-origin', () => {
    it('adds an origin to both files, and a second run changes nothing', () => {
      const dir = sandbox();
      run(dir, 'https://runit.example');
      const once = FILES.map((f) => readFileSync(join(dir, f), 'utf8'));
      expect(listIn(once[0]!, TS_RE)).toEqual([...ALSO_SERVED_FROM, 'https://runit.example']);
      expect(listIn(once[1]!, DENO_RE)).toEqual([...ALSO_SERVED_FROM, 'https://runit.example']);

      run(dir, 'https://runit.example/');
      expect(FILES.map((f) => readFileSync(join(dir, f), 'utf8'))).toEqual(once);

      run(dir, 'https://www.runit.example');
      expect(listIn(readFileSync(join(dir, FILES[1]!), 'utf8'), DENO_RE)).toEqual([
        ...ALSO_SERVED_FROM,
        'https://runit.example',
        'https://www.runit.example',
      ]);
    });

    it('refuses what would never match an Origin header', () => {
      const dir = sandbox();
      for (const bad of ['http://runit.example', 'https://runit.example/path', 'not a url', 'https://*.example']) {
        expect(() => run(dir, bad)).toThrow();
      }
    });
  });
});
