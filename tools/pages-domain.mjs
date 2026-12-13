#!/usr/bin/env node
/**
 * `node tools/pages-domain.mjs <hostname> [--apply|--status]` -- attach a custom domain to the
 * `runit-app` Cloudflare Pages project (.TECH No Excuses), by API, the moment the domain is known.
 *
 *   (no flag)   DRY RUN. Reads the project's domains and prints what --apply would send, and the
 *               exact DNS record the registrar must hold. Writes nothing.
 *   --apply     POST /accounts/{id}/pages/projects/runit-app/domains {"name": "<hostname>"}.
 *               A PRODUCTION CHANGE: run it inside the Sunday window, and read back with --status.
 *   --status    Read the domain's own state (pending / active, and what it is waiting for).
 *
 * pages.dev KEEPS ANSWERING. Attaching a domain adds a name to the project; it removes none, so
 * the TestFlight build, every printed QR and `INVITE_ORIGIN` keep working unchanged.
 *
 * WHICH RECORD, AND WHY IT DEPENDS ON THE NAME (Cloudflare's own docs for Pages custom domains):
 *   - a SUBDOMAIN (www.example.tech) needs one CNAME at ANY DNS host:  www  CNAME  runit-app.pages.dev
 *   - an APEX (example.tech) needs the zone's NAMESERVERS to be Cloudflare's, because Pages
 *     proves an apex through Cloudflare DNS. A registrar that only edits records cannot do it
 *     unless it offers CNAME-flattening / ALIAS at the apex (then: @ ALIAS runit-app.pages.dev).
 *   So the answer to "can we serve the apex" is a question for the registrar's DNS page.
 *
 * CREDENTIALS. CLOUDFLARE_API_TOKEN and CLOUDFLARE_ACCOUNT_ID come from the environment or
 * `.env.local` through `envLocal`, are used inside this process and are printed nowhere. The token
 * needs "Cloudflare Pages: Edit" on the account and nothing else.
 */
import { envLocal } from './lib/env.mjs';

const PROJECT = 'runit-app';
const PAGES_HOST = `${PROJECT}.pages.dev`;
const API = 'https://api.cloudflare.com/client/v4';

const args = process.argv.slice(2);
const host = args.find((a) => !a.startsWith('--'));
const APPLY = args.includes('--apply');
const STATUS = args.includes('--status');

export function dnsRecordFor(hostname) {
  const labels = hostname.split('.');
  if (labels.length < 2) throw new Error(`"${hostname}" is not a hostname`);
  const apex = labels.length === 2;
  return apex
    ? {
        kind: 'apex',
        record: `@  ALIAS/CNAME-flattened  ${PAGES_HOST}`,
        note:
          'An apex needs the zone on Cloudflare nameservers (or a registrar that flattens a CNAME at the ' +
          'apex). If the registrar offers neither, serve www.<domain> and make the apex forward to it at the registrar.',
      }
    : {
        kind: 'subdomain',
        record: `${labels.slice(0, -2).join('.')}  CNAME  ${PAGES_HOST}`,
        note: 'One CNAME at any DNS host is enough.',
      };
}

export function validHostname(h) {
  return /^(?=.{4,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,}$/.test(h ?? '');
}

async function cf(method, path, body) {
  const token = envLocal('CLOUDFLARE_API_TOKEN');
  const account = envLocal('CLOUDFLARE_ACCOUNT_ID');
  if (!token || !account) {
    console.error('FAIL: CLOUDFLARE_API_TOKEN and CLOUDFLARE_ACCOUNT_ID are needed (environment or .env.local).');
    process.exit(1);
  }
  const res = await fetch(`${API}/accounts/${account}/pages/projects/${PROJECT}${path}`, {
    method,
    headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
    body: body ? JSON.stringify(body) : undefined,
  });
  const json = await res.json().catch(() => ({}));
  return { status: res.status, ok: res.ok && json.success !== false, json };
}

const show = (d) =>
  `  ${d.name}  status=${d.status}` +
  (d.validation_data?.status ? `  validation=${d.validation_data.status}` : '') +
  (d.verification_data?.status ? `  verification=${d.verification_data.status}` : '') +
  (d.validation_data?.error_message ? `  error="${d.validation_data.error_message}"` : '');

if (process.argv[1] && import.meta.url.endsWith(process.argv[1].split('/').pop())) {
  if (!validHostname(host)) {
    console.error('usage: node tools/pages-domain.mjs <hostname> [--apply|--status]');
    process.exit(2);
  }
  const list = await cf('GET', '/domains');
  if (!list.ok) {
    console.error(`FAIL: could not read the project's domains (HTTP ${list.status}). Errors: ${JSON.stringify(list.json.errors ?? [])}`);
    process.exit(1);
  }
  const have = list.json.result ?? [];
  console.log(`project ${PROJECT} currently answers on:`);
  for (const d of have) console.log(show(d));
  const mine = have.find((d) => d.name === host);

  if (STATUS) {
    console.log(mine ? `\n${host}:\n${show(mine)}` : `\n${host} is not attached to ${PROJECT}.`);
    process.exit(mine && mine.status === 'active' ? 0 : 3);
  }

  const dns = dnsRecordFor(host);
  console.log(`\nDNS the registrar must hold (${dns.kind}):\n  ${dns.record}\n  ${dns.note}`);

  if (!APPLY) {
    console.log(`\nDRY RUN. --apply would send:\n  POST /accounts/<id>/pages/projects/${PROJECT}/domains  {"name":"${host}"}`);
    process.exit(0);
  }
  if (mine) {
    console.log(`\n${host} is already attached; nothing to send.`);
    process.exit(0);
  }
  const made = await cf('POST', '/domains', { name: host });
  if (!made.ok) {
    console.error(`FAIL: Cloudflare refused (HTTP ${made.status}): ${JSON.stringify(made.json.errors ?? [])}`);
    process.exit(1);
  }
  console.log(`\nattached:\n${show(made.json.result)}\nNow check with --status once the DNS record is in place.`);
}
