import type { RunitEvent } from '@/data/types';
import { whenAndWhere } from './format';

/**
 * Turning an event into something you can hand to a person: a link, a message, and a
 * calendar file.
 *
 * PURE ON PURPOSE. No React, no Expo, no platform. Everything here is a string in and a
 * string out, because the parts that are easy to get subtly wrong -- iCalendar escaping
 * and line folding -- are exactly the parts a device test cannot see. A malformed .ics
 * does not error; the calendar app simply declines to import it, and you find out when a
 * guest says nothing arrived.
 */

/**
 * WHERE INVITATIONS LIVE. One constant, because four things must agree about it: this
 * link, `app.json`'s `associatedDomains`, the association file under `web/.well-known/`,
 * and the host actually serving them. `src/lib/invite.test.ts` asserts the first three;
 * only a device can check the fourth.
 *
 * A Cloudflare Pages subdomain rather than the GitHub Pages site the legal pages use, and
 * the reason is narrow: Apple serves the association file from the DOMAIN ROOT, and
 * `runit-legal` is a project site that can only ever answer under `/runit-legal/`. The
 * apex `tortoisewolfe.github.io` 404s and no user-site repo exists. Pages also cannot set
 * a Content-Type -- it returns `application/octet-stream` for an extensionless file,
 * measured against `runit-legal/.nojekyll`, where Apple documents `application/json`.
 *
 * NOT `runit.pages.dev`, AND THIS IS THE INTERESTING PART. That name is taken -- by a
 * stranger, serving an OAuth callback page that answers 200 on EVERY path. It was in this
 * constant for one commit, which pointed every QR we generate at somebody else's website.
 * `pages.dev` names are global and first-come.
 *
 * The unit tests did not catch it and could not: they assert that this constant, app.json
 * and the association file AGREE, which they did. Agreement is not ownership, and a 200 is
 * not ownership either. `pnpm verify:links` is the check that can tell the difference,
 * because it reads the BODY back and looks for our own appID in it.
 */
export const INVITE_ORIGIN = 'https://runit-app.pages.dev';

/**
 * HOSTS WE USED TO MINT LINKS FROM, AND STILL ACCEPT SCANS FROM.
 *
 * `INVITE_ORIGIN` is a ONE-WAY DOOR without this, and that is the whole reason it exists.
 * `codeFromScan` below refused any `/i/CODE` link whose origin was not the single origin the
 * app happened to be built with -- so the day that constant moves, EVERY ALREADY-DISTRIBUTED
 * ARTEFACT STOPS WORKING. Not degrades: stops. A printed QR on a card, the committed poster
 * at `design/device/qr-poster.png`, and every invitation minted by the generator at
 * `design/brand/invite-template.html` all encode the origin that was current when they were
 * made, and a guest scanning one gets a camera that sees the code and does nothing. There is
 * no error, because a refused scan is indistinguishable from a QR the lens has not resolved
 * yet -- it presents as a scanner that hangs.
 *
 * RunIt is a tenant on `scripthammer.com` by decision and expects to move to its own apex
 * domain. This list is what turns that move from a migration into a value edit: retire the
 * old origin into it, and yesterday's cards keep working.
 *
 * IT WIDENS WHAT IS ACCEPTED, NEVER WHAT IS PRODUCED. `joinLink` and `EventQr` keep minting
 * `INVITE_ORIGIN` alone, so nothing new is ever stamped with a dead host. An entry here is a
 * statement about paper already in the world.
 *
 * ONLY HOSTS WE HAVE ACTUALLY CONTROLLED may be listed, and the reason is written in the
 * constant above: `runit.pages.dev` was in `INVITE_ORIGIN` for one commit and belongs to a
 * stranger whose site answers 200 on every path. An origin added here carelessly is a
 * standing instruction to trust somebody else's server. Empty until a host is genuinely
 * retired -- and `pnpm verify:links` only ever checks the CURRENT one, so entries here are
 * unverified by construction.
 */
export const RETIRED_ORIGINS: readonly string[] = [];

/**
 * ADDRESSES THAT SERVE THE SAME APP BESIDE `INVITE_ORIGIN` -- the public .tech domain, once
 * it exists (.TECH No Excuses). THIS LIST IS THE ONE SETTING.
 *
 * `pnpm site:add-origin https://<domain>` writes it, and writes the one other file that must
 * agree with it (`supabase/functions/delete-account/index.ts`, whose CORS allowlist is what
 * lets a browser on that address delete a party). `invite.test.ts` fails if the two differ.
 *
 * WHAT IS DELIBERATELY NOT HERE, AND WHY EACH IS SAFE. `INVITE_ORIGIN`, `app.json`'s
 * associated domains and the QR all stay on the pages.dev host: a universal link needs a
 * native build to change, and a QR printed with either address must still open. A scan of a
 * link on a host in this list is accepted by `codeFromScan`; nothing we mint points at it.
 * Supabase auth needs no entry at all: sign-in is a six-digit code (no redirect link is in
 * any template) and anonymous sign-in has no origin check.
 */
export const ALSO_SERVED_FROM: readonly string[] = [];

/**
 * Every origin a `/i/CODE` link may legitimately arrive from.
 *
 * `retired` IS A PARAMETER FOR THE SAME REASON `icsFor` TAKES A CLOCK: a test that cannot
 * supply a value cannot assert the behaviour. `RETIRED_ORIGINS` is empty and must stay empty
 * until a host is genuinely retired, so without this seam the multi-origin path would be
 * untestable -- and it was: the first version of the test asserted
 * `acceptedOrigins()` equals `[INVITE_ORIGIN, ...RETIRED_ORIGINS]`, which is
 * `[INVITE_ORIGIN, ...[]]`, which is `[INVITE_ORIGIN]`. Deleting the spread entirely left it
 * green. The mechanism that makes retirement work was provably unprotected, by a test written
 * to protect it.
 */
export function acceptedOrigins(
  retired: readonly string[] = RETIRED_ORIGINS,
  alsoServed: readonly string[] = ALSO_SERVED_FROM,
): readonly string[] {
  return [INVITE_ORIGIN, ...alsoServed, ...retired];
}

/**
 * The invitation link, and the string the QR encodes.
 *
 * IT USED TO BE `runit://join?code=…`, and this docblock used to explain that it "only
 * resolves on a phone that already has Runit installed. To anyone else it is a dead
 * string." That was true, and it made a printed QR useless to exactly the person a
 * printed card is for -- a stranger at the door who does not have the app.
 *
 * An https link fixes both ends. With the association file in place iOS hands it straight
 * to the app, code and all, and it survives the trip through the App Store on a fresh
 * install. Without it -- and it is UNVERIFIED here, since checking needs a real iPhone --
 * the link still opens a page that shows the code big enough to type. That is the point
 * worth keeping: this change is an improvement even if the association never validates,
 * because the failure mode went from silence to a readable page.
 *
 * `/i/` rather than `/join?code=`: it is shorter on a printed card, it makes a smaller
 * QR, and it keeps the association file's path matching to one unambiguous prefix.
 */
export function joinLink(code: string): string {
  return `${INVITE_ORIGIN}/i/${encodeURIComponent(code.trim().toUpperCase())}`;
}

/**
 * The custom scheme, kept and no longer the payload.
 *
 * Still registered and still instant when the app IS installed, so the web fallback page
 * offers it as a manual escape hatch for the case iOS did not hand the link over -- most
 * often a fresh install that has not yet fetched the association file. Nothing shared
 * with a guest uses it, because to anyone without the app it remains a dead string.
 */
export function appSchemeLink(code: string): string {
  return `runit://join?code=${encodeURIComponent(code.trim().toUpperCase())}`;
}

/**
 * THE MESSAGE IS THE INVITATION, and for a while nothing was.
 *
 * `web/i/index.html` used to headline the word "RunIt" and print the join code at 42px with
 * no sentence saying what to do with it, because it was hand-written as a universal-link
 * fallback and then became the first screen a guest ever saw. It cannot be fixed into an
 * invitation either: it CANNOT name the event, deliberately -- `event_preview` is granted to
 * `authenticated` only, so that guessing codes stays behind the anonymous sign-in rate limit.
 *
 * So the split is: the message says WHAT and WHEN and WHERE, the page gets the app onto the
 * phone, the app runs the evening. This function is the message, and it is the only artefact
 * in the product that has ever explained what the code is for.
 *
 * NUMBERED STEPS, because the failure it exists to prevent is not "the guest cannot find the
 * link" -- it is the guest installing the app, opening it cold, and meeting an empty field
 * with no idea what a code is. There is no deferred deep link on this distribution and there
 * cannot be one: that mechanism rides on the Play Install Referrer, which a sideloaded APK
 * never receives, and TestFlight carries no payload. The code cannot survive the install, so
 * the message carries it in a form a person can still read after installing.
 *
 * THE DATE IS COMPOSED IN THE EVENT'S OWN ZONE, never the phone's, for the same reason
 * `JoinScreen` does it: a guest standing in the barn should read the same time as the sign on
 * the door. `whenAndWhere` is the same function that screen uses, so a guest who reads the
 * text and then the app does not meet two different descriptions of one evening.
 *
 * PLAIN TEXT, and it has to stay that way. This goes through `Share.share({ message })` into
 * whatever the host picked -- SMS, a group chat, mail. Markdown, HTML and smart quotes all
 * arrive as literal characters somewhere.
 */
export function shareMessage(
  event: Pick<RunitEvent, 'name' | 'code' | 'venue' | 'doorsLabel' | 'startsAt' | 'timezone'>,
): string {
  const code = event.code.toUpperCase();
  // ONE COMPOSITION, shared with the join screen's subtitle and the chat tab's event line
  // (`whenAndWhere`, src/lib/format.ts). This used to be built here by hand and again in
  // JoinScreen, with a comment in each noting the other existed.
  const when = whenAndWhere(event);

  const lines = [`You're invited to ${event.name}.`];
  if (when) lines.push(when);
  /*
   * STEP ONE STOPPED BEING AN INSTALL WHEN #78 SHIPPED, and this line was still asking for
   * one. "Get RunIt" is the sentence that lost a party: S7Y9RX went out with forty seats and
   * produced ZERO anonymous sign-ins, and an install is where the funnel ended. The same
   * link now opens the party in a browser -- the bridge page leads with that button -- so an
   * invitation that says "get the app" is understating what a tap actually does, to exactly
   * the people who were never going to install anything.
   *
   * "Open the party" is true on both routes: the link lands on the bridge, which offers the
   * browser first and the app underneath. Nothing about the URL changed.
   */
  lines.push(
    '',
    `1. Open the party:  ${joinLink(event.code)}`,
    '2. Pick a nickname. No app needed.',
    `3. Your code is  ${code}`,
    '',
    'No account, no phone number.',
  );
  return lines.join('\n');
}

/**
 * THE EMAIL A HOST SENDS HER GUEST LIST -- the pure half of `invitees.send`.
 *
 * `send` promised to open Mail "pre-addressed" and opened a blank share sheet, so a host
 * built a list, tapped Send, and typed everybody again. This decides which addresses go where
 * and what the message says; the composer that opens it is a device concern and lives in
 * `share.ts`.
 *
 * BCC, NEVER TO. The join screen promises "guests can't see each other", and a To line of
 * forty addresses breaks that in the first email anybody receives. There is no parameter here
 * that could put a recipient anywhere else.
 *
 * ONE INVITATION. The body IS `shareMessage`, the same text the Share button writes, so the
 * two cannot drift -- the rule `whenAndWhere` exists to enforce one level down.
 *
 * Phone numbers are not accepted, deliberately. A group text puts every guest's number in one
 * thread they can all read, which is the same promise broken louder; phones go through Share,
 * where the host picks recipients in Messages.
 */
export function inviteEmail(
  event: Pick<RunitEvent, 'name' | 'code' | 'venue' | 'doorsLabel' | 'startsAt' | 'timezone'>,
  emails: readonly (string | null | undefined)[],
): { bcc: string[]; subject: string; body: string } {
  return { bcc: bccList(emails), subject: `You're invited to ${event.name}`, body: shareMessage(event) };
}

/**
 * The addresses a BCC line should carry: trimmed, lowercased, de-duplicated, blanks dropped.
 *
 * Lowercased because `Ruth@x.com` and `ruth@x.com` are one person and double-mailing her is the
 * fastest way to look broken -- the rule `invitees.add` and the unique index already hold. ONE
 * copy of it, shared by the email and by Copy addresses, so the list a host pastes and the list
 * a composer opens with cannot disagree.
 */
export function bccList(emails: readonly (string | null | undefined)[]): string[] {
  const seen = new Set<string>();
  const out: string[] = [];
  for (const raw of emails) {
    const addr = (raw ?? '').trim().toLowerCase();
    if (!addr || seen.has(addr)) continue;
    seen.add(addr);
    out.push(addr);
  }
  return out;
}

/**
 * ONE FIELD, AN EMAIL OR A PHONE NUMBER, told apart by shape.
 *
 * The guest-list field was email-only, and the contacts picker is the only other way a phone
 * number arrives -- which does not exist on a desktop. So a host at a laptop could not put a
 * phone number on her list at all.
 *
 * AN `@` MEANS EMAIL, and then it has to look like one. Otherwise, digits with the usual
 * punctuation mean a phone. Anything else is refused rather than filed as an email, which is
 * what the field used to do with whatever it was given.
 *
 * A phone is RETURNED AS TYPED. The database folds formats through `phone_key`, so
 * "(555) 555-0100" and "5555550100" are one row -- normalising here would be a second, weaker
 * copy of a rule this does not own.
 */
export function addressFromInput(raw: string): { email: string } | { phone: string } | null {
  const s = raw.trim();
  if (!s) return null;
  if (s.includes('@')) return /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(s) ? { email: s } : null;
  // Seven digits is the shortest local number worth calling one; fifteen is E.164's ceiling.
  return /^\+?\d{7,15}$/.test(s.replace(/[\s().-]/g, '')) ? { phone: s } : null;
}

/**
 * THE LONGEST mailto: THIS WILL HAND TO A MAIL APP. Some clients refuse a URL past roughly
 * 2,000 characters, and they do not say so -- the composer opens with the recipient list cut
 * short or does not open at all. Kept under that with room to spare.
 */
export const MAILTO_BUDGET = 1900;

/**
 * The same email as a `mailto:` URL, for the web, where there is no native composer to hand
 * recipients to.
 *
 * NULL PAST THE BUDGET, NEVER A TRUNCATED LIST. Cutting the BCC line to fit would invite some
 * guests and silently not the rest -- a host would see "sent" over people who never got
 * anything. Null sends her to Copy addresses, which has no length limit.
 *
 * Every value is `encodeURIComponent`-ed. Unencoded, the ampersand in "Sam & Riley's Wedding"
 * starts a new parameter, and the mail app shows a subject of "You're invited to Sam ".
 */
export function inviteMailto(
  event: Pick<RunitEvent, 'name' | 'code' | 'venue' | 'doorsLabel' | 'startsAt' | 'timezone'>,
  emails: readonly (string | null | undefined)[],
): string | null {
  return mailtoFor(inviteEmail(event, emails));
}

/** The message `inviteEmail` builds, as a `mailto:`. The web composer's only input. */
export function mailtoFor(m: { bcc: readonly string[]; subject: string; body: string }): string | null {
  if (m.bcc.length === 0) return null;
  const url =
    'mailto:?' +
    [
      `bcc=${m.bcc.map(encodeURIComponent).join(',')}`,
      `subject=${encodeURIComponent(m.subject)}`,
      `body=${encodeURIComponent(m.body)}`,
    ].join('&');
  return url.length <= MAILTO_BUDGET ? url : null;
}

/**
 * WHAT A HOST MAY CONCLUDE AFTER THE COMPOSER CLOSES -- and the answer is usually "less than
 * you would like".
 *
 * `sent` is the only outcome that stamps `invitedAt`, because it is the only one anything
 * CONFIRMED. `invitees.send`'s own docblock has said since #60 that a date beside a message
 * nobody sent is worse than no date at all.
 */
export type ComposeOutcome = 'sent' | 'unconfirmed' | 'cancelled' | 'unavailable';

/**
 * `expo-mail-composer`'s status, mapped. Here rather than in `share.ts` because that file's
 * rule is that it holds no logic worth testing, and this is exactly the kind that goes wrong
 * quietly.
 *
 * `saved` is a DRAFT, not a send. `undetermined` is what Android reports whether the person
 * sent the email or backed out of it -- the OS will not say -- so it is `unconfirmed`, not
 * `sent`. Treating it as sent would stamp every dismissed composer on every Android phone.
 */
export function outcomeFromMailStatus(status: string): ComposeOutcome {
  if (status === 'sent') return 'sent';
  if (status === 'cancelled' || status === 'saved') return 'cancelled';
  return 'unconfirmed';
}

/**
 * READING A QR BACK -- the inverse of `joinLink`, and the whole of #28 that can be tested
 * without a camera.
 *
 * A scanner hands you whatever the code contained, and the interesting failures are all
 * string failures rather than camera failures: a link with a trailing slash, a code in the
 * wrong case, a QR from a DIFFERENT app that happens to be pointed at the lens, a printed
 * card photographed with a query string appended by whatever shared it. So the parsing
 * lives here, pure, beside the function that produced the string in the first place.
 *
 * WHAT IT ACCEPTS, deliberately narrow:
 *   - `https://<our origin>/i/HOUSE7` -- what our own QR encodes.
 *   - `runit://join?code=HOUSE7` -- the custom scheme, still registered.
 *   - a bare `HOUSE7`, because a code printed as text is a real thing to scan.
 *
 * WHAT IT REFUSES, and this is the half worth having: an `/i/` link on ANY OTHER HOST.
 * Accepting one would mean a QR sticker on a lamppost could put an arbitrary code into the
 * field of an app that is about to send a nickname somewhere -- and `INVITE_ORIGIN` was
 * pointed at a stranger's website for one commit, so "the host does not matter" is not a
 * hypothesis this codebase gets to hold.
 *
 * It returns the code UPPERCASED and trimmed, because that is what `join_event` compares
 * (`upper(code) = upper(btrim(p_code))`) and what the field expects.
 */
export function codeFromScan(
  raw: string,
  accepted: readonly string[] = acceptedOrigins(),
): string | null {
  const text = raw.trim();
  if (!text) return null;

  // A bare code, which is also what the field itself holds. Anchored and length-bounded:
  // `join_event` mints six characters from a 31-letter alphabet, and a loose match here
  // would accept the first word of any text QR in the room.
  if (/^[A-Za-z0-9]{4,12}$/.test(text)) return text.toUpperCase();

  let url: URL;
  try {
    url = new URL(text);
  } catch {
    return null;
  }

  if (url.protocol === 'runit:') {
    // `runit://join?code=X` parses with host 'join' in the WHATWG parser, so the code is
    // read from the query rather than the path.
    const code = url.searchParams.get('code');
    return code && /^[A-Za-z0-9]{4,12}$/.test(code.trim()) ? code.trim().toUpperCase() : null;
  }

  // Origin, not hostname: a `http://` copy of our own host is somebody else's server as
  // far as this is concerned.
  //
  // The CURRENT host or a RETIRED one. Cards printed before a move have to keep working --
  // see `RETIRED_ORIGINS`. Everything else is still refused, including a plausible typo of
  // our own name, which is the case the `runit.pages.dev` incident was.
  if (!accepted.includes(url.origin)) return null;
  const m = /^\/i\/([A-Za-z0-9]{4,12})\/?$/.exec(url.pathname);
  return m ? m[1]!.toUpperCase() : null;
}

/* ------------------------------------------------------------------ iCalendar */

/**
 * RFC 5545 §3.3.11: backslash, semicolon and comma are escaped, and a literal newline
 * becomes `\n`. Miss any one and the property silently swallows the rest of the line --
 * a venue called "Smith, Hall" would truncate the location at "Smith".
 */
function escapeText(v: string): string {
  return v
    .replace(/\\/g, '\\\\')
    .replace(/;/g, '\\;')
    .replace(/,/g, '\\,')
    .replace(/\r?\n/g, '\\n');
}

/**
 * RFC 5545 §3.1: no line may exceed 75 OCTETS, and a continuation begins with one space.
 *
 * Octets, not characters -- so this measures UTF-8 bytes. An event named with emoji or
 * accents folds sooner than its length suggests, and a naive character count produces a
 * file that some parsers accept and others reject, which is the worst kind of bug to
 * chase.
 */
function fold(line: string): string {
  const enc = new TextEncoder();
  if (enc.encode(line).length <= 75) return line;

  const out: string[] = [];
  let cur = '';
  let curBytes = 0;
  // Iterating by code point, not by UTF-16 unit, so a surrogate pair is never split in
  // half -- half a pair is not a character and breaks the file.
  for (const ch of line) {
    const chBytes = enc.encode(ch).length;
    // 74 leaves room for the leading space every continuation line carries.
    const limit = out.length === 0 ? 75 : 74;
    if (curBytes + chBytes > limit) {
      out.push(cur);
      cur = ch;
      curBytes = chBytes;
    } else {
      cur += ch;
      curBytes += chBytes;
    }
  }
  if (cur) out.push(cur);
  return out.map((l, i) => (i === 0 ? l : ` ${l}`)).join('\r\n');
}

/** iCalendar UTC form: 20261017T200000Z. */
function stamp(iso: string): string {
  return new Date(iso).toISOString().replace(/[-:]/g, '').replace(/\.\d{3}/, '');
}

/**
 * A single-event calendar file.
 *
 * WHY A FILE RATHER THAN expo-calendar. Writing to the user's calendar needs a calendar
 * PERMISSION, and Runit does not otherwise want one. Handing over an .ics asks for
 * nothing, works with whatever calendar app they actually use, and is a string plus a
 * temp file. FIDELITY note K already argues Runit should not request a permission it does
 * not need; this is the same reasoning applied again.
 *
 * `now` is injectable because DTSTAMP is "when this file was made" and a test that cannot
 * fix it cannot assert the output.
 */
export function icsFor(
  event: Pick<RunitEvent, 'id' | 'name' | 'code' | 'venue' | 'startsAt' | 'doorsLabel'>,
  now: () => string = () => new Date().toISOString(),
): string {
  const description = [
    `Join in RunIt with code ${event.code.toUpperCase()}`,
    event.doorsLabel.trim(),
    joinLink(event.code),
  ]
    .filter(Boolean)
    .join('\n');

  const lines = [
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    'PRODID:-//Runit//Event Companion//EN',
    'CALSCALE:GREGORIAN',
    'METHOD:PUBLISH',
    'BEGIN:VEVENT',
    // Stable per event, so importing twice updates one entry rather than making two.
    `UID:${event.id}@runit.app`,
    `DTSTAMP:${stamp(now())}`,
    `DTSTART:${stamp(event.startsAt)}`,
    `SUMMARY:${escapeText(event.name)}`,
    ...(event.venue.trim() ? [`LOCATION:${escapeText(event.venue)}`] : []),
    `DESCRIPTION:${escapeText(description)}`,
    'END:VEVENT',
    'END:VCALENDAR',
  ];

  // CRLF is required by the spec, not a Windows habit. Some parsers tolerate bare LF;
  // enough do not that it is worth being correct.
  return lines.map(fold).join('\r\n') + '\r\n';
}

/** A filesystem-safe name for the .ics, derived from the event. */
export function icsFilename(event: Pick<RunitEvent, 'name'>): string {
  const slug = event.name
    .toLowerCase()
    // Apostrophes are DROPPED rather than treated as separators: "Riley's" should slug
    // to "rileys", not "riley-s".
    .replace(/['’]/g, '')
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 40);
  return `${slug || 'event'}.ics`;
}
