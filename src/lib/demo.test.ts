import { readFileSync } from 'node:fs';
import { join } from 'node:path';

import { DEMO_CODE, demoNickname } from './demo';

const migration = readFileSync(
  join(__dirname, '../../supabase/migrations/00000000000000_schema.sql'),
  'utf8',
);

describe('the standing demo party', () => {
  it('uses the code the database seeds, so the button and the party cannot disagree', () => {
    // Same shape as tokens.test.ts re-parsing theme.css: the migration is the other half.
    const seeded = migration.match(
      /insert into public\.app_settings \(key, value\) values \('demo_event_code', '"([A-Z0-9]{6})"'::jsonb\)/,
    );
    expect(seeded).not.toBeNull();
    expect(seeded![1]).toBe(DEMO_CODE);
  });

  it('is a code join_event can find: six characters, upper case', () => {
    expect(DEMO_CODE).toMatch(/^[A-Z0-9]{6}$/);
  });

  it('names a stranger Guest plus four digits, always inside join_event\'s 40-character limit', () => {
    for (const r of [0, 0.0001, 0.5, 0.9999]) {
      const name = demoNickname(() => r);
      expect(name).toMatch(/^Guest \d{4}$/);
      expect(name.length).toBeLessThanOrEqual(40);
    }
  });

  it('is never reached through a host seat: demo_reset deletes every hosts row of the event', () => {
    const body = migration.slice(migration.indexOf('function public.demo_reset()'));
    expect(body).toContain('delete from public.hosts');
  });
});
