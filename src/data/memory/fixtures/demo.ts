/**
 * THE STANDING DEMO PARTY, AS A COLD VISITOR MEETS IT (.TECH No Excuses).
 *
 * A stranger opens the website, has no code, and taps "No code? Try the demo party". Against
 * Supabase that is `join_event('TRYRUN', 'Guest 1234')` from an anonymous session -- so before
 * it they are in NO event, and after it the event is current. That is exactly `joinable`: this
 * seed has `event: null` (the join screen draws the plain form, which is where the button
 * lives) and an event only the demo code reaches.
 *
 * Photo moderation is ON and no host seat exists, like the real one (`demo_reset()`), so the
 * journey can assert that a photo a stranger sends waits and is not shown to the room.
 *
 * The code is `DEMO_CODE` and nothing else: a second literal here is how this fixture and the
 * button would one day disagree about which party "the demo" is.
 */
import { DEMO_CODE } from '@/lib/demo';
import { wallClockToInstant } from '@/lib/format';

import type { Seed } from '../MemoryRepository';
import { emptySeed } from './empty';

const DAY = new Date().toISOString().slice(0, 10);
const ZONE = 'America/New_York';

const event = {
  id: 'evt_demo',
  code: DEMO_CODE,
  name: 'RunIt demo party',
  venue: 'Your phone, right now',
  startsAt: wallClockToInstant(DAY, '09:00', ZONE),
  timezone: ZONE,
  doorsLabel: 'Open all day',
  // The `event` tier: 200 seats and no expiry, so a busy afternoon never meets a cap.
  tier: 'event' as const,
  activeFolderId: 'fld_demo',
  nowScheduleItemId: null,
  guestCount: 0,
  invitedCount: 0,
  photoModeration: true,
};

export const demoSeed: Seed = {
  ...emptySeed,
  joinable: event,
  // A joining stranger holds a guest seat and no host seat, as in production.
  holdsHostSeat: false,
  myGuestId: 'gst_demo',
  folders: [{ id: 'fld_demo', name: 'Everyone', position: 0, photoCount: 0 }],
};
