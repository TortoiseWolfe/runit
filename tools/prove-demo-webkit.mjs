#!/usr/bin/env node
/**
 * THE .TECH GATE, AS A STRANGER ON AN IPHONE WOULD MEET IT, in WebKit at an iPhone viewport.
 *
 * `pnpm prove:guest` drives Chromium and a code the script itself seeded. This drives the other
 * engine an iPhone ships and starts from the website's front door -- "No code? Try the demo
 * party" -- so it answers the three things the entry stands or falls on:
 *
 *   1. the demo party opens with one tap and no code,
 *   2. the music search returns songs and a request lands in the queue,
 *   3. a photo uploads and reads "Waiting for host".
 *
 * AGAINST A LOCAL STACK ONLY, and it refuses a non-loopback --api for the reason
 * `prove-guest-web.mjs` states: it writes rows. Run `select public.demo_reset();` first so the
 * party is in its starting state. It cannot stand in for Safari on a real phone (the camera
 * sheet and Safari's own autoplay and permission rules are not WebKit-in-a-container), so the
 * Sunday step for Jonathan stays on his phone; this is what makes that step a confirmation.
 *
 *   pnpm export:web:guest   (with EXPO_PUBLIC_SUPABASE_URL and the publishable key set to the stack)
 *   node tools/prove-demo-webkit.mjs --api=http://127.0.0.1:54421
 */
import { webkit, devices } from '@playwright/test';
import { mkdirSync } from 'node:fs';
import { join } from 'node:path';
import { deflateSync } from 'node:zlib';

import { serveDir } from './lib/serve.mjs';

const ROOT = join(import.meta.dirname, '..');
const DIST = join(ROOT, 'dist-guest');
const OUT = join(ROOT, 'test-results/demo-webkit');

const red = (s) => `\x1b[31m${s}\x1b[0m`;
const green = (s) => `\x1b[32m${s}\x1b[0m`;
const arg = (k, d) => process.argv.find((a) => a.startsWith(`--${k}=`))?.slice(k.length + 3) ?? d;

const API = arg('api', 'http://127.0.0.1:54421');
if (!['127.0.0.1', 'localhost', '::1'].includes(new URL(API).hostname)) {
  console.error(red(`REFUSED: --api points at ${new URL(API).hostname}, which is not loopback.`));
  process.exit(1);
}

/** A real, decodable 200x150 PNG made here, so the upload path has actual pixels to shrink. */
function makePng(w, h) {
  const crcTable = Array.from({ length: 256 }, (_, n) => {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    return c >>> 0;
  });
  const crc = (buf) => {
    let c = 0xffffffff;
    for (const b of buf) c = crcTable[(c ^ b) & 0xff] ^ (c >>> 8);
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
  ihdr[8] = 8; // bit depth
  ihdr[9] = 2; // colour type: RGB
  const raw = Buffer.alloc((w * 3 + 1) * h);
  for (let y = 0; y < h; y++) {
    raw[y * (w * 3 + 1)] = 0;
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
const server = await serveDir(DIST);
const browser = await webkit.launch();
const context = await browser.newContext({ ...devices['iPhone 14'] });
const page = await context.newPage();
const consoleErrors = [];
page.on('console', (m) => m.type() === 'error' && consoleErrors.push(m.text().slice(0, 180)));

let failure = null;
try {
  await page.goto(server.url, { waitUntil: 'domcontentloaded' });
  console.log(`  engine: WebKit, viewport ${JSON.stringify(page.viewportSize())}`);

  // 1. ONE TAP, NO CODE.
  await page.waitForSelector('[data-testid="join-try-demo"]', { timeout: 45_000 });
  await page.getByTestId('join-try-demo').click();
  await page.getByTestId('chat-feed').waitFor({ timeout: 30_000 });
  console.log(green('  1. "No code? Try the demo party" opened the party (Chat is up) with nothing typed'));

  // 2. MUSIC SEARCH RETURNS SONGS, AND A REQUEST LANDS.
  await page.getByTestId('tab-music').click();
  await page.getByTestId('request-input').fill('dont stop believin');
  await page.getByTestId('request-suggestions').waitFor({ timeout: 20_000 });
  const first = page.getByTestId('request-suggestions').locator('[role="button"], [data-testid]').first();
  const suggestion = (await page.getByTestId('request-suggestions').innerText()).split('\n').filter(Boolean)[0];
  await first.click().catch(() => {});
  await page.getByTestId('request-submit').click();
  await page.waitForFunction(() => /believ/i.test(document.querySelector('[data-testid="music-queue"]')?.textContent ?? ''), null, { timeout: 20_000 });
  console.log(green(`  2. music search answered ("${suggestion}") and the request is in the queue`));
  await page.screenshot({ path: join(OUT, 'music.png') });

  // 3. A PHOTO UPLOADS AND WAITS FOR THE HOST.
  await page.getByTestId('tab-photos').click();
  // Promise.all, so a chooser that never opens is reported HERE with the screen, not as an
  // unhandled rejection that skips the failure screenshot.
  const [chooser] = await Promise.all([
    page.waitForEvent('filechooser', { timeout: 15_000 }),
    page.locator('[data-testid="shutter"], [data-testid="shutter-small"]').first().click(),
  ]);
  await chooser.setFiles({ name: 'party.png', mimeType: 'image/png', buffer: makePng(200, 150) });
  await page.waitForSelector('[data-testid^="waiting-"]', { timeout: 45_000 });
  console.log(green('  3. a photo uploaded and shows "Waiting for host"'));
  await page.screenshot({ path: join(OUT, 'photos.png') });
} catch (e) {
  failure = e;
  await page.screenshot({ path: join(OUT, 'fail.png'), fullPage: true }).catch(() => {});
  console.error(red(`\nFAIL: ${e.message}`));
  console.error(`  url:  ${page.url()}`);
  const body = await page.evaluate(() => document.body.innerText).catch(() => '');
  if (body) console.error(`  body: ${body.slice(0, 500).replace(/\n/g, ' / ')}`);
}

if (consoleErrors.length) {
  console.log(`\n  ${consoleErrors.length} console error(s):`);
  for (const e of consoleErrors.slice(0, 8)) console.log(`    ${e}`);
}
await browser.close();
server.close();
if (!failure) {
  console.log(green('\nOK: the demo party works in WebKit at an iPhone viewport.'));
  console.log('  NOT covered here: Safari itself, the real camera sheet, a .tech address. Those need his phone.');
}
process.exit(failure ? 1 : 0);
