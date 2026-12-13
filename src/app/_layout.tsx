import { useMemo, useSyncExternalStore } from 'react';
import { Text, View } from 'react-native';
import { GestureHandlerRootView } from 'react-native-gesture-handler';
import {
  SafeAreaFrameContext,
  SafeAreaInsetsContext,
  SafeAreaProvider,
  useSafeAreaInsets,
  type Metrics,
} from 'react-native-safe-area-context';
import { StatusBar } from 'expo-status-bar';
import { Stack } from 'expo-router';

/* eslint-disable no-restricted-imports -- This file, and only this file, picks
   the repository implementation. The ESLint boundary rule exists to stop every
   OTHER file doing it; swapping in a Supabase adapter should be a one-line
   change here and nothing else. */
import { MemoryRepository } from '@/data/memory/MemoryRepository';
import { weddingSeed } from '@/data/memory/fixtures/wedding';
import { demoSeed } from '@/data/memory/fixtures/demo';
import { emptySeed } from '@/data/memory/fixtures/empty';
import { guestSeed } from '@/data/memory/fixtures/guest';
import { housePartySeed } from '@/data/memory/fixtures/houseParty';
import { endedSeed } from '@/data/memory/fixtures/ended';
import { freshSeed } from '@/data/memory/fixtures/fresh';
import { invitedSeed } from '@/data/memory/fixtures/invited';
import { hostingSeed } from '@/data/memory/fixtures/hosting';
import { flakyTransfer } from '@/data/memory/fixtures/flakyTransfer';
import { SupabaseRepository } from '@/data/supabase/SupabaseRepository';
/* eslint-enable no-restricted-imports */

import { RepositoryProvider } from '@/state/RepositoryProvider';
import { ToastProvider } from '@/state/ToastProvider';
import { ThemeProvider, contentMaxWidth, useTheme } from '@/theme';

/**
 * The fidelity harness renders in a browser, where safe-area-context reports
 * zeros -- which would silently collapse every inset the design depends on.
 * Under EXPO_PUBLIC_FIDELITY=1 we inject real iPhone 16 Pro geometry so the web
 * export is measurable against the canvas. 62/34 are measured from
 * design/ios-frame.jsx, not guessed.
 *
 * `initialMetrics` ALONE DID NOT DO THIS, AND SAID NOTHING (#7). Read the package:
 * `NativeSafeAreaProvider.web.js` appends a fixed element padded with
 * `env(safe-area-inset-*)`, reads it back on mount and calls `onInsetsChange` --
 * and in a browser those values are ZERO. So the injected metrics were the
 * initial state of a `useState` that was overwritten a tick later, every time.
 * Measured from the pixels before it was measured from the source: the 402x874
 * and 414x896 presets, which inject 62 and 44, both produced a first non-background
 * row at 5pt, and the first container computed `padding-top: 0px`.
 *
 * WHAT THAT COST is the reason this is a note and not a one-liner. Lane D compares
 * `design/renders/` -- drawn from the canvas, whose artboards pad 66/70/28 BECAUSE
 * of the device frame -- against `design/screenshots/`, shot with those insets
 * absent. Every Lane D judgement made before this rested on two images with a
 * systematic ~60pt vertical offset, read as close enough.
 *
 * So the metrics are ALSO pushed straight into the two contexts `useSafeAreaInsets`
 * and `useSafeAreaFrame` actually read, inside the provider, where nothing
 * overwrites them. `initialMetrics` stays because it is correct on native and it is
 * what the first paint uses before the web provider clobbers it.
 */
/** Never fires: the value is constant, we only need the server/client split. */
const subscribeNever = () => () => {};

/**
 * `WIDTHxHEIGHTxTOPxBOTTOM`, defaulting to iPhone 16 Pro -- the geometry
 * design/renders/ was drawn at and Lane B compares against.
 *
 * It is overridable because the App Store screenshot preset renders at 414x896
 * (1242x2688 at 3x, the size Apple's upload panel demands), and 414x896 is an
 * iPhone 11 Pro Max, whose top inset is 44 rather than 62. Injecting 62 into a
 * 414-wide frame put every screen's content ~18pt too high -- riding up under
 * where the status bar belongs, which in a store screenshot reads as an app that
 * ignores the notch.
 */
const FIDELITY_FRAME = (process.env.EXPO_PUBLIC_FIDELITY_FRAME ?? '402x874x62x34')
  .split('x')
  .map(Number);

const FIDELITY_METRICS: Metrics = {
  frame: { x: 0, y: 0, width: FIDELITY_FRAME[0]!, height: FIDELITY_FRAME[1]! },
  insets: { top: FIDELITY_FRAME[2]!, left: 0, right: 0, bottom: FIDELITY_FRAME[3]! },
};

function Chrome() {
  const { isDark, tokens, scheme } = useTheme();
  // Read through the hook every screen reads, not from the constant: this is the value
  // that was silently zero for months (#7), and a probe echoing FIDELITY_METRICS would
  // have agreed with itself the whole time.
  const insets = useSafeAreaInsets();
  // Client-only render. The server must emit nothing here: writing the scheme
  // into the static HTML says "light", the client then says "dark", and that is
  // a hydration text mismatch (React #418) -- a warning of our own making, in
  // the console where real errors need to be visible.
  //
  // useSyncExternalStore with differing server/client snapshots is the
  // idiomatic way to express this. A setState-in-effect mount flag does the
  // same job but is exactly what the React Compiler rules reject.
  const mounted = useSyncExternalStore(subscribeNever, () => true, () => false);
  return (
    <>
      {mounted && process.env.EXPO_PUBLIC_FIDELITY === '1' && (
        <>
          <Text testID="scheme-probe" style={{ position: 'absolute', opacity: 0 }}>{scheme}</Text>
          {/*
            THE GATE FOR #7. `initialMetrics` was discarded by the web provider and nothing
            said so, so the harness spent months comparing screenshots taken with no insets
            against renders drawn with them. `pnpm shots` reads this back and fails if it
            does not match the frame the export was built with -- a red gate rather than a
            drift nobody can see.
          */}
          <Text testID="inset-probe" style={{ position: 'absolute', opacity: 0 }}>
            {`${insets.top}x${insets.bottom}`}
          </Text>
        </>
      )}
      <StatusBar style={isDark ? 'light' : 'dark'} />
      {/* ONE CENTERED COLUMN, SET HERE BECAUSE THIS IS THE ONLY PLACE THAT REACHES EVERYTHING.
          Full-bleed ground outside, the app capped at `contentMaxWidth` inside. On a phone the
          column is the phone and nothing moves; on a desktop it stops a form field stretching
          across the monitor. See `contentMaxWidth` in src/theme/layout.ts. */}
      <View style={{ flex: 1, backgroundColor: tokens.base100, alignItems: 'center' }}>
        <View style={{ flex: 1, width: '100%', maxWidth: contentMaxWidth }}>
          <Stack
            screenOptions={{
              headerShown: false,
              contentStyle: { backgroundColor: tokens.base100 },
            }}
          >
          </Stack>
        </View>
      </View>
    </>
  );
}

export default function RootLayout() {
  const fidelity = process.env.EXPO_PUBLIC_FIDELITY === '1';

  /**
   * Opt-in flaky transfer, for verification only.
   *
   * The in-memory adapter completes a transfer instantly, because nothing is
   * being sent anywhere -- so `uploading` and `failed` are unreachable, and the
   * progress bar and Retry button would ship with nothing able to exercise them.
   * This injects a transfer that reports progress and then fails once.
   *
   * TWO TRIGGERS, because one platform each:
   *
   * `EXPO_PUBLIC_FLAKY=1` is the portable one -- Metro inlines EXPO_PUBLIC_* at
   * bundle time, so it reaches the Android and iOS dev clients, and a build made
   * without it does not contain the branch at all. That is the gate: not a
   * runtime check someone could guess past, but an absent code path.
   *
   * `?flaky=1` is web-only and additionally gated on EXPO_PUBLIC_FIDELITY, so the
   * Playwright suite can drive it per-test without restarting Metro. It reads
   * `window.location`, which is why it cannot serve native: React Native defines
   * `window` but not a navigable location, so the query string does not exist
   * there. Verified by trying -- the retry path was invisible on the emulator
   * until the env trigger was added.
   *
   * A deliberately-breaking upload path is a fixture, never a feature.
   */
  const flakyEnv = process.env.EXPO_PUBLIC_FLAKY === '1';
  const flakyQuery =
    fidelity &&
    typeof window !== 'undefined' &&
    typeof window.location?.search === 'string' &&
    new URLSearchParams(window.location.search).get('flaky') === '1';
  const flaky = flakyEnv || flakyQuery;

  /**
   * Boot with NO event, the way a cold open against Supabase actually looks.
   *
   * Same shape as `?flaky=1` above and gated the same way, for the same reason: it is a
   * fixture, not a feature, and it must not exist in a build that did not ask for it.
   * Without this the suite can only render worlds where the data is already there --
   * which is how three inert controls reached a phone.
   */
  const emptyWorld =
    fidelity &&
    typeof window !== 'undefined' &&
    typeof window.location?.search === 'string' &&
    new URLSearchParams(window.location.search).get('empty') === '1';

  /**
   * Boot as a HOST WHO CAME BACK -- two events made, standing in neither (#17).
   *
   * Where every host is the second time she opens the app: the anonymous session persists,
   * so she keeps her identity and loses `event.current`. `weddingSeed` cannot stand in,
   * because there the join screen is an INVITATION and the list is a secondary control;
   * here the list is the only thing on the screen that leads anywhere, which is the state
   * the issue is about.
   */
  const hostingWorld =
    fidelity &&
    typeof window !== 'undefined' &&
    typeof window.location?.search === 'string' &&
    new URLSearchParams(window.location.search).get('hosting') === '1';

  /**
   * Boot with no event but a resolvable INVITATION -- the state a link or a QR puts a
   * guest in, and the only one of the three in which `event.lookUp` does any work.
   *
   * `?empty=1` is the cold open; this is the one step after it. Both had to exist as
   * separate worlds because they differ in exactly the thing under test: with no
   * preview the join screen must fall back to "An event", and with one it must not.
   */
  /**
   * Boot with the live connection already broken -- #45.
   *
   * `MemoryRepository` has no socket, so it is `live` by definition and the connection pill
   * is UNREACHABLE in the only lane that can screenshot it. That is precisely the gap
   * `?empty=1` was added to close: the failure is never "the control is broken", it is "no
   * test can reach the state where the control matters".
   *
   * `stale` rather than `reconnecting` because it is the state with a control on it.
   */
  const staleWorld =
    fidelity &&
    typeof window !== 'undefined' &&
    typeof window.location?.search === 'string' &&
    new URLSearchParams(window.location.search).get('stale') === '1';

  /** `?demo=1` -- a cold visitor who can reach the standing demo party by its code alone. */
  const demoWorld =
    fidelity &&
    typeof window !== 'undefined' &&
    typeof window.location?.search === 'string' &&
    new URLSearchParams(window.location.search).get('demo') === '1';

  const invitedWorld =
    fidelity &&
    typeof window !== 'undefined' &&
    typeof window.location?.search === 'string' &&
    new URLSearchParams(window.location.search).get('invited') === '1';

  /**
   * Boot the event a host MADE IN THE APP, twenty minutes in -- #70.
   *
   * `invitedCount` 0, `guestCount` 4. That pairing exists in no other seed, and its
   * absence is exactly why "Send to 0 guests" survived 326 journeys: both furnished
   * fixtures hardcode a non-zero `invitedCount` (180 and 8), so every assertion the suite
   * has ever made about the composer was made in a world where the number happens to be
   * true. `create_event` mints 0 and nothing in the product raises it.
   *
   * The same gap `?empty=1` and `?stale=1` were added to close, one more time: the
   * failure is never "the control is wrong", it is "no test can reach the state where the
   * control is wrong".
   */
  const freshWorld =
    fidelity &&
    typeof window !== 'undefined' &&
    typeof window.location?.search === 'string' &&
    new URLSearchParams(window.location.search).get('fresh') === '1';

  /**
   * `?ended=1` -- the party that is over (#41). A free event ten days past its start, so
   * `event_is_open()` is false and every write is refused while every read still works.
   * No other seed can reach it: the wedding is on a tier with no expiry and the two free
   * ones are current. Same reason `?empty=1` and `?stale=1` exist.
   */
  const endedWorld =
    fidelity &&
    typeof window !== 'undefined' &&
    typeof window.location?.search === 'string' &&
    new URLSearchParams(window.location.search).get('ended') === '1';

  /**
   * `?guest=1` boots `guestSeed` -- the wedding, seen by somebody who is ONLY a guest (#76).
   *
   * Every other seed answers `holdsHostSeat: true` on purpose, so the harness can reach the
   * host artboards through `RoleSwitch`. The consequence stayed invisible until the supply
   * side needed a control drawn for people who are NOT staff: no journey could render a
   * plain guest, so "Want your own? →" was unreachable in the only lane that screenshots a
   * screen, and deleting it left the board green. Same reason `?empty=1` and `?stale=1`
   * exist -- the failure is that the harness cannot reach the world, not that the control
   * is broken.
   */
  /**
   * `?free=1` boots `housePartySeed` -- the FREE TIER, sitting against every one of its
   * boundaries: 3 guests of 10, 8 invited, one host, one folder.
   *
   * CLAUDE.md has recorded for months that only `MemoryRepository.test.ts` could reach this
   * fixture and that "no lane that renders a screen has ever seen a capped event". That gap
   * is what made App Store screenshots dishonest: every walked screen came from the demo
   * wedding, an Event-tier party with 172 guests, and #69 called shipping those "a
   * configuration the product cannot produce" -- true, and truer now that v1 ships free-only
   * with no purchase path.
   */
  const freeWorld =
    fidelity &&
    typeof window !== 'undefined' &&
    typeof window.location?.search === 'string' &&
    new URLSearchParams(window.location.search).get('free') === '1';

  const guestWorld =
    fidelity &&
    typeof window !== 'undefined' &&
    typeof window.location?.search === 'string' &&
    new URLSearchParams(window.location.search).get('guest') === '1';

  /**
   * The one place an implementation is named.
   *
   * NOT a straight swap, and the reason is worth stating: all 142 e2e runs boot
   * `dist/` against `weddingSeed` through MemoryRepository, with a webServer that
   * only serves static files. Repointing this line unconditionally would make the
   * whole Playwright suite depend on a live network and a seeded database -- so
   * the suite would go from proving the screens to proving nothing, in one commit.
   *
   * So the backend is chosen by env. EXPO_PUBLIC_* is inlined by Metro at bundle
   * time, so a build made without it does not contain the Supabase branch at all;
   * the harness never sets it and keeps its 142 runs unchanged. The honest cost is
   * that those runs then prove nothing about the adapter, which is what the
   * two-devices-on-one-code gate exists to cover -- and issue #20, which is the
   * standing proposal to close it with a throwaway project rather than a device.
   */
  const repository = useMemo(
    () =>
      process.env.EXPO_PUBLIC_BACKEND === 'supabase'
        ? SupabaseRepository.create()
        : MemoryRepository.create(
            // Order matters: `?invited=1` is a strictly more furnished empty world, so
            // it has to be read before the plainer flag can claim the same request.
            // Order matters: each is a strictly more furnished empty world, so the richer
            // flags have to be read before a plainer one claims the same request.
            demoWorld
              ? demoSeed
              : freeWorld
              ? housePartySeed
              : guestWorld
              ? guestSeed
              : endedWorld
              ? endedSeed
              : freshWorld
                ? freshSeed
                : hostingWorld
                  ? hostingSeed
                  : invitedWorld
                    ? invitedSeed
                    : emptyWorld
                      ? emptySeed
                      : weddingSeed,
            {
              ...(flaky ? { transfer: flakyTransfer({ steps: [0.4], failAttempts: [1] }) } : {}),
              ...(staleWorld ? { connection: 'stale' as const } : {}),
            },
          ),
    [flaky, demoWorld, emptyWorld, invitedWorld, staleWorld, hostingWorld, freshWorld, endedWorld, guestWorld, freeWorld],
  );

  const app = (
    <ThemeProvider>
      <RepositoryProvider repository={repository}>
        <ToastProvider>
          <Chrome />
        </ToastProvider>
      </RepositoryProvider>
    </ThemeProvider>
  );

  return (
    <GestureHandlerRootView style={{ flex: 1 }}>
      <SafeAreaProvider {...(fidelity ? { initialMetrics: FIDELITY_METRICS } : {})}>
        {/*
          INSIDE the provider, not instead of it: the provider still measures, still
          works on a device, and these two contexts are simply the last word under the
          harness. Anything else -- a CSS variable, a fidelity-only wrapper View --
          would inset the pixels while `useSafeAreaInsets()` kept returning zeros, and
          every screen that adds an inset to its own padding would then be measuring
          the wrong number. See the note above.
        */}
        {fidelity ? (
          <SafeAreaFrameContext.Provider value={FIDELITY_METRICS.frame}>
            <SafeAreaInsetsContext.Provider value={FIDELITY_METRICS.insets}>
              {app}
            </SafeAreaInsetsContext.Provider>
          </SafeAreaFrameContext.Provider>
        ) : (
          app
        )}
      </SafeAreaProvider>
    </GestureHandlerRootView>
  );
}
