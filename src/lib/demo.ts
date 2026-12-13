/**
 * THE STANDING DEMO PARTY -- the one a stranger can walk into from the website without a code.
 *
 * ONE SETTING, ON PURPOSE. The code lives here and nowhere else in the app; the database side
 * is `public.demo_event_code()` (it reads `app_settings.demo_event_code`), so moving the demo to
 * another party is two values edited together and `demo.test.ts` reads the migration to fail if
 * they ever disagree.
 *
 * WHAT A STRANGER CAN AND CANNOT DO IN IT is decided by the database, not by this file, and it
 * is the ordinary guest rules with approval switched on: they can read, add a song, vote, send
 * a photo (which only they can see until a host approves it -- and nobody holds the host seat),
 * rename themselves, report and block. They cannot post an announcement, change the run of
 * show or reach any host control. An hourly reset (`public.demo_reset()`) clears what they left.
 *
 * THE CODE IS NOT A SECRET. It is shipped in the bundle so the button can work, and a guest who
 * types it on the join screen gets exactly the same party. That is the point of a demo.
 */
export const DEMO_CODE = 'TRYRUN';

/**
 * A name nobody typed. The join screen asks for a nickname and a stranger who only wants to look
 * around should not have to invent one; "Guest 4821" is also obviously not a real person, which
 * matters in a room that is shared with every other visitor until the next reset.
 *
 * `random` is a parameter for the reason `icsFor` takes a clock: a test that cannot supply a
 * value cannot assert the shape.
 */
export function demoNickname(random: () => number = Math.random): string {
  const n = Math.floor(random() * 10000);
  return `Guest ${String(n).padStart(4, '0')}`;
}
