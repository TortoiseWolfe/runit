#!/usr/bin/env node
/**
 * THE .TECH GATE AGAINST THE LIVE SITE, as two strangers on iPhones (WebKit, iPhone 14 viewport).
 *
 * `prove-demo-webkit.mjs` drives a build served from `dist-guest/` at a LOCAL stack and refuses
 * anything else, because it writes rows. This is its sibling for the day the party is live: it
 * opens a published address and writes to PRODUCTION on purpose, so it is run once, by hand,
 * in the Sunday window, and never from `run-checks.sh`.
 *
 *   node tools/prove-demo-live.mjs --url=https://runit-app.pages.dev
 *
 * Stranger A opens the site, taps "No code? Try the demo party" (nothing typed), asks for a song
 * the type-ahead finds, and uploads a photo; it must read "Waiting for host". Stranger B is a
 * second, separate browser context -- a different anonymous identity -- who joins the same party
 * and must NOT see A's photo: no "waiting-" tile and no extra album tile. Each run leaves two
 * anonymous auth users, one song request and one photo; `demo_reset()` clears the request at the
 * top of the hour and the photo sweep removes the bytes about an hour and five minutes after.
 */
import { webkit, devices } from '@playwright/test';
import { mkdirSync } from 'node:fs';
import { join } from 'node:path';
import { deflateSync } from 'node:zlib';

const ROOT = join(import.meta.dirname, '..');
const OUT = join(ROOT, 'test-results/demo-live');
const red = (s) => `\x1b[31m${s}\x1b[0m`;
const green = (s) => `\x1b[32m${s}\x1b[0m`;
const arg = (k) => process.argv.find((a) => a.startsWith(`--${k}=`))?.slice(k.length + 3);

const URL_ = arg('url');
if (!URL_ || new URL(URL_).protocol !== 'https:') {
  console.error(red('need --url=https://<the live site>'));
  process.exit(2);
}

function makePng(w, h) {
  const table = Array.from({ length: 256 }, (_, n) => {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    return c >>> 0;
  });
  const crc = (buf) => {
    let c = 0xffffffff;
    for (const b of buf) c = table[(c ^ b) & 0xff] ^ (c >>> 8);
    return (c ^ 0xffffffff) >>> 0;
  };
  const chunk = (type, data) => {
    const len = Buffer.alloc(4);
    len.writeUInt32BE(data.length);
    const body = Buffer.concat([Buffer.from(type), data]);
    const sum = Buffer.alloc(4);
    sum.writeUInt32BE(crc(body));
    return Buffer.concat([len, body, sum]);
  };
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(w, 0);
  ihdr.writeUInt32BE(h, 4);
  ihdr[8] = 8;
  ihdr[9] = 2;
  const raw = Buffer.alloc((w * 3 + 1) * h);
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      const o = y * (w * 3 + 1) + 1 + x * 3;
      raw[o] = (x * 255) / w;
      raw[o + 1] = (y * 255) / h;
      raw[o + 2] = 160;
    }
  }
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk('IHDR', ihdr),
    chunk('IDAT', deflateSync(raw)),
    chunk('IEND', Buffer.alloc(0)),
  ]);
}

mkdirSync(OUT, { recursive: true });
const browser = await webkit.launch();
const stranger = async (name) => {
  const context = await browser.newContext({ ...devices['iPhone 14'] });
  const page = await context.newPage();
  const errors = [];
  page.on('console', (m) => m.type() === 'error' && errors.push(m.text().slice(0, 160)));
  await page.goto(URL_, { waitUntil: 'domcontentloaded' });
  await page.waitForSelector('[data-testid="join-try-demo"]', { timeout: 45_000 });
  await page.getByTestId('join-try-demo').click();
  await page.getByTestId('chat-feed').waitFor({ timeout: 30_000 });
  console.log(green(`  ${name}: the demo party opened with one tap and nothing typed`));
  return { page, errors };
};
const tiles = (page) => page.locator('[data-testid^="tile-"]').count();

let failure = null;
let a = null;
try {
  a = await stranger('A');

  await a.page.getByTestId('tab-music').click();
  await a.page.getByTestId('request-input').fill('dont stop believin');
  await a.page.getByTestId('request-suggestions').waitFor({ timeout: 20_000 });
  const suggestion = (await a.page.getByTestId('request-suggestions').innerText()).split('\n').filter(Boolean)[0];
  await a.page.getByTestId('request-suggestions').locator('[role="button"], [data-testid]').first().click().catch(() => {});
  await a.page.getByTestId('request-submit').click();
  await a.page.waitForFunction(() => /believ/i.test(document.querySelector('[data-testid="music-queue"]')?.textContent ?? ''), null, { timeout: 20_000 });
  console.log(green(`  A: music search answered ("${suggestion}") and the request is in the queue`));
  await a.page.screenshot({ path: join(OUT, 'a-music.png') });

  await a.page.getByTestId('tab-photos').click();
  await a.page.waitForTimeout(1500);
  const before = await tiles(a.page);
  const [chooser] = await Promise.all([
    a.page.waitForEvent('filechooser', { timeout: 15_000 }),
    a.page.locator('[data-testid="shutter"], [data-testid="shutter-small"]').first().click(),
  ]);
  await chooser.setFiles({ name: 'party.png', mimeType: 'image/png', buffer: makePng(200, 150) });
  await a.page.waitForSelector('[data-testid^="waiting-"]', { timeout: 45_000 });
  console.log(green(`  A: the photo uploaded and shows "Waiting for host" (${before} approved tiles beside it)`));
  await a.page.screenshot({ path: join(OUT, 'a-photos.png') });

  // B: a separate context, so a separate anonymous identity, joins the SAME party after the upload.
  const b = await stranger('B');
  await b.page.getByTestId('tab-photos').click();
  await b.page.waitForTimeout(4000);
  const waitingForB = await b.page.locator('[data-testid^="waiting-"]').count();
  const tilesForB = await tiles(b.page);
  await b.page.screenshot({ path: join(OUT, 'b-photos.png') });
  if (waitingForB !== 0) throw new Error(`B sees ${waitingForB} waiting photo(s): A's upload leaked`);
  if (tilesForB !== before) throw new Error(`B sees ${tilesForB} tiles, A saw ${before} before uploading: A's photo is visible to B`);
  console.log(green(`  B: sees ${tilesForB} approved tiles and no waiting photo, so A's upload is visible only to A`));
  for (const [n, s] of [['A', a], ['B', b]]) {
    if (s.errors.length) console.log(`  ${n} console errors: ${s.errors.slice(0, 5).join(' | ')}`);
  }
} catch (e) {
  failure = e;
  if (a) await a.page.screenshot({ path: join(OUT, 'fail.png'), fullPage: true }).catch(() => {});
  console.error(red(`\nFAIL: ${e.message}`));
  if (a) console.error(`  url: ${a.page.url()}`);
}
await browser.close();
if (!failure) {
  console.log(green(`\nOK: ${URL_} lets a stranger into the demo party, search a song, and upload a photo only they see.`));
  console.log('  NOT covered: real Safari, the real camera sheet. Those need his phone.');
}
process.exit(failure ? 1 : 0);
