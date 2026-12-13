import { useRef, useState } from "react";
import {
  Keyboard,
  KeyboardAvoidingView,
  Linking,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  View,
} from "react-native";
import { useLocalSearchParams, useRouter } from "expo-router";

import { Button } from "@/components/ui/Button";
import { Screen } from "@/components/ui/Screen";
import { Toast } from "@/components/ui/Toast";
import {
  useAccount,
  useEvent,
  useLoadMyEvents,
  useLookUpInvite,
  useMyOtherEvents,
  usePreview,
} from "@/state/hooks";
import { useJoinActions } from "@/state/actions";
import { useToast } from "@/state/ToastProvider";
import { icsFilename, icsFor, INVITE_ORIGIN } from "@/lib/invite";
import { openMaps } from "@/lib/maps";
import { QrScanner } from "./QrScanner";
import { AccountRow } from '@/components/ui/AccountRow';
import { ReportLink } from '@/components/ui/ReportLink';
import { MyEventsList } from "@/components/ui/MyEventsList";
import { whenAndWhere } from "@/lib/format";
import { DEMO_CODE, demoNickname } from "@/lib/demo";
import { shareIcs } from "@/lib/share";
import {
  alpha,
  border,
  eyebrow,
  radius,
  tracking,
  useTheme,
  weight,
} from "@/theme";

/**
 * Artboard 01.
 *
 * Canvas: `padding: 70px 24px 40px`, column, gap 28. The 70 and 40 include the
 * mockup's fake status bar and home indicator, so <Screen top="page"
 * bottom="page"> re-derives them from real insets. Everything else is verbatim.
 */
export function JoinScreen() {
  const { tokens, fade, depth, depthCss } = useTheme();
  /* #80. Null for nearly everyone here -- see the sign-in link at the bottom of this file. */
  const accountEmail = useAccount();
  /*
   * WHAT `<MyEventsList hideCurrent />` BELOW ACTUALLY DRAWS, which is not `useMyEvents()`.
   * The sign-in link chooses its words by whether that list is there, so it has to ask the
   * same question the list asks -- `useMyOtherEvents` is the one place that rule lives.
   * `?fresh=1` is the case that separates them: one event in `mine`, nothing on screen,
   * because the only event is the one you are standing in.
   */
  const listedAbove = useMyOtherEvents().length > 0;
  const router = useRouter();
  const event = useEvent();
  const preview = usePreview();
  const { join } = useJoinActions();
  const { show } = useToast();

  /**
   * `?code=` FIRST, and the order matters more than it looks.
   *
   * The canvas pre-fills the code and calls it "scanned the QR", and until now the
   * seeded event supplied that. Against Supabase it cannot: `events_read` admits
   * members only, so `event` is NULL until you have already joined. A guest arriving
   * at this screen for the first time would see an empty field and no event name --
   * the canvas's promise, broken by the backend that makes the app real.
   *
   * A link carrying the code is what restores it, which is why this is the param
   * rather than the seed that wins. Three shapes land here: `https://<origin>/i/HOUSE7`
   * via `src/app/i/[code].tsx`, the `runit://join?code=HOUSE7` scheme, and a plain
   * `/join?code=HOUSE7`. Before any of it the route read no params at all and dropped the
   * code on the floor.
   */
  const params = useLocalSearchParams<{ code?: string; report?: string }>();
  const [code, setCode] = useState(
    (typeof params.code === "string" ? params.code : undefined) ??
      event?.code ??
      "",
  );
  // One lookup, on arrival, for the code the link carried. `params.code` is stable
  // for the life of this screen, so this fires once. Typing into the field below does
  // NOT re-run it -- see useLookUpInvite.
  useLookUpInvite(typeof params.code === "string" ? params.code : undefined);

  /**
   * The invitation, from whichever source can supply one.
   *
   * `current` first: once you are in, it is the same event plus everything a member is
   * allowed to see, and it stays live. `preview` is the half a non-member can have.
   * Before this existed there was only `current`, so an invitation showed nothing at
   * all until it had already been accepted.
   */
  const invite = event ?? preview;

  /**
   * "Fri, Sep 11 · Doors 7:00 PM · The living room", assembled here rather than stored.
   *
   * The canvas drew this as one string and the fixtures copied it whole --
   * `doorsLabel` used to read "Sat, Oct 17 · Doors 4:00 PM · Willow Barn". It carried
   * the date and the venue because nothing could derive either, which also meant the
   * date could not be wrong: it was never computed from `startsAt`, so it never
   * disagreed with it out loud. It disagreed silently instead. HOUSE7 on the live
   * project holds a start time of 11:13 AM under a label reading "Doors 7:00 PM".
   *
   * Composed from the parts, an event that has not had its time set now says so. It is
   * `whenAndWhere` rather than a local copy so that this screen, the invitation message
   * and the chat tab's event line cannot drift into three descriptions of one evening.
   */
  const subtitle = invite ? whenAndWhere(invite) : "";

  const [nickname, setNickname] = useState("");
  const [hostKey, setHostKey] = useState("");
  const [joined, setJoined] = useState(false);
  // Refreshed when this screen's session state changes, so claiming a seat or closing an
  // event leaves the list describing where this identity actually stands (#17).
  useLoadMyEvents(joined);
  const [scanning, setScanning] = useState(false);
  /**
   * What a SCAN put in the field, so the invitation is looked up for it (#28).
   *
   * `useLookUpInvite` is deliberately driven by `params.code` and not by `code`: typing
   * must not fire a lookup per keystroke, which would be a request per character and an
   * oracle handed out one letter at a time. A scan is neither -- it is one complete code,
   * arriving once -- so it gets its own stable input, and the invitation appears the same
   * way it does for someone who tapped a link.
   */
  const [scannedCode, setScannedCode] = useState<string | undefined>(undefined);
  useLookUpInvite(scannedCode);
  const nicknameRef = useRef<TextInput>(null);
  const hostKeyRef = useRef<TextInput>(null);

  const onDirections = async () => {
    const venue = invite?.venue?.trim();
    if (!venue) return;
    // Says something true either way. A phone with no app registered for the scheme is rare
    // and is not a crash -- but silence after a tap is the failure this repo keeps closing.
    if (!(await openMaps(venue))) show(`No map app here. It is at ${venue}.`);
  };

  const onAddToCalendar = async () => {
    // `invite`, not `event`: the whole point of the preview is that this works from a
    // link, before joining. `icsFor` takes a Pick<RunitEvent, ...> that an
    // EventPreview satisfies exactly -- including `id`, which is the calendar UID, so
    // adding the invitation and then joining does not produce two entries.
    if (!invite) return;
    const shared = await shareIcs(icsFilename(invite), icsFor(invite));
    // Reporting the outcome rather than assuming it. On a desktop browser there is no
    // share sheet at all, and a button that silently does nothing is the failure this
    // pill spent months demoted to a View to avoid.
    show(
      shared
        ? "Calendar file ready."
        : "Calendar export needs the app on a phone.",
    );
  };

  const onJoin = async () => {
    // The form is submitted; the keyboard has no remaining job -- and it is now
    // POSSIBLE to press this with the keyboard up, which it was not before. <Toast>
    // sits 126pt off the floor (tabBar.contentHeight + inset + 29) and the keyboard
    // is ~291, so every join failure would render behind it. Measured on device: the
    // window does not resize, so nothing moves the toast out from under the IME.
    Keyboard.dismiss();
    const ok = await join(code, nickname, hostKey);
    if (ok) setJoined(true);
  };

  /**
   * "Try the demo party": the door for somebody with no code. It goes through the same `join`
   * as the form -- same toast, same navigation -- with the standing demo code and a name nobody
   * typed, so there is exactly one way into a party and the demo cannot grow a second.
   */
  const onTryDemo = async () => {
    Keyboard.dismiss();
    const ok = await join(DEMO_CODE, demoNickname(), "");
    if (ok) setJoined(true);
  };

  const inputStyle = [
    s.input,
    { boxShadow: depthCss.groove },
    {
      borderColor: tokens.base300,
      backgroundColor: tokens.base100,
      color: tokens.baseContent,
    },
  ];

  return (
    /**
     * The KAV is OUTSIDE <Screen>, and that is derived rather than preferred.
     *
     * RN computes its padding as `frame.y + frame.height - keyboardTop`, where
     * `frame` comes from its own onLayout -- PARENT-relative -- while keyboardTop is
     * screen-absolute. Inside <Screen> the frame would start below the safe-area
     * padding and under-pad by exactly `insets.top + insetDelta.page`, forcing
     * keyboardVerticalOffset to become a live expression of the top inset. Outermost,
     * its parent is the router's screen container, which starts at window y=0 because
     * `headerShown: false` is global -- so the arithmetic lands on the keyboard height
     * exactly and the offset is 0. If a header is ever added to /join, that stops
     * being true and the offset becomes the header height.
     *
     * behavior is 'padding' on ANDROID TOO, which is not the conventional choice and
     * was measured rather than assumed: this app sets `edgeToEdgeEnabled=true` and
     * targets SDK 36, which makes `android:windowSoftInputMode="adjustResize"` INERT.
     * On the emulator with the IME shown, the app window stayed (0,0,1080,2400) and
     * "Run it" stayed at y 1566-1627 while the keyboard's top edge was ~1494 -- the
     * button was painted underneath and unreachable, exactly as on iOS. Evidence:
     * design/device/android-join-keyboard.BROKEN-before-fix.png. Do not "correct"
     * this to iOS-only without re-running that measurement.
     */
    <KeyboardAvoidingView behavior="padding" style={s.avoid}>
      <Screen top="page" bottom="page" style={s.screen}>
        {/*
          keyboardShouldPersistTaps is not optional here -- it is part of the same
          edit. Introducing a ScrollView imports RN's 'never' default, under which the
          FIRST tap on "Run it" with the keyboard up is swallowed to dismiss the
          keyboard and never reaches the button. Without it this change would make the
          reported symptom worse, not better.

          contentContainerStyle carries flexGrow:1 so the content container fills the
          scroll frame the way Screen's flex:1 filled it before. It used to let the
          canvas footer pin itself to the bottom with marginTop:'auto'; that footer is
          gone (#114), and anything pinned to the bottom here again will need it.
        */}
        <ScrollView
          contentContainerStyle={s.content}
          keyboardShouldPersistTaps="handled"
          keyboardDismissMode="on-drag"
          showsVerticalScrollIndicator={false}
        >
          <View>
            <Text
              style={[
                s.eyebrow,
                { color: alpha(tokens.baseContent, fade.muted) },
              ]}
            >
              {invite ? "You're invited to" : 'Join an event'}
            </Text>
            {/* IT STOPS CLAIMING AN INVITATION IT CANNOT SHOW.
                "You're invited to / An event" was the literal first two lines a guest read
                after installing and opening the app themselves -- the commonest arrival
                there is, because the code cannot survive an install on this distribution.
                It asserts an invitation and then fails to name it, which reads as the app
                having lost something.

                A code that resolves to NOTHING renders identically, deliberately
                (`hooks.ts` swallows the lookup failure), so a typo produced the same screen
                as a cold open and the guest only learned after pressing Run it. Same words
                now do honest work: with a preview it is an invitation, without one it is an
                instruction. */}
            <Text style={[s.title, { color: tokens.baseContent }]}>
              {invite?.name ?? 'Enter your code'}
            </Text>
            <Text
              testID="join-subtitle"
              style={[
                s.subtitle,
                { color: alpha(tokens.baseContent, fade.body) },
              ]}
            >
              {subtitle}
            </Text>
            {/* An aggregate count, and deliberately nothing more -- no names, no
                avatars. It reads as social proof before you commit, and it is what
                makes the e2e suite able to prove that joining INCREMENTS the room
                rather than merely that the room reads 173 afterwards. Before this
                existed there was no screen showing the count pre-join, so a seed of
                173 that never incremented was indistinguishable from a seed of 172
                that did. See tests/e2e/join.spec.ts and FIDELITY note J.

                `event`, NOT `invite`, and that is the one place the two must differ on
                this screen. `event_preview` withholds guest_count deliberately -- a
                headcount for a room you have not entered is the first crack in "guests
                can't see each other", three lines further down this same screen. So an
                invitation from a link shows the name, the date and the venue, and does
                not tell you how many people are already there. */}
            {event ? (
              <Text
                testID="join-guest-count"
                style={[
                  s.alreadyHere,
                  { color: alpha(tokens.baseContent, fade.muted) },
                ]}
              >
                {event.guestCount} already here
              </Text>
            ) : null}
            {/* PRESSABLE AT LAST. This was a View with the comment "wire it back up when
                expo-calendar lands" -- and it turns out expo-calendar was the wrong target.
                Handing over an .ics needs no calendar permission, works with whatever app the
                guest actually uses, and is a string plus a temp file. FIDELITY note K makes
                the same argument about the microphone: do not ask for a permission the
                feature does not need. */}
            {/* RENDERED ONLY WHEN THERE IS SOMETHING TO ADD, and that is the fix for a
                device report. It used to be `disabled={!event}`, and against Supabase
                `events_read` admits members only -- so on a cold open `event` is null,
                the title falls back to "An event", the date and venue are blank, and
                this pill sits there inert. It was reported as "the first button doesn't
                even work", which is exactly how a disabled control with no explanation
                reads: as broken software.

                A control that cannot act should not be drawn. `tests/e2e/empty-world.spec.ts`
                holds the general form of this -- nothing visible may be aria-disabled --
                because the same boolean also made Show QR and Share invite inert, and
                each was found separately, on a phone. */}
            {/* WHERE IS IT, answered without validating anything. The venue is free text on
                purpose -- "Melva's" is a better answer for a guest than a street number --
                so this hands the text to the phone's own map and lets it resolve, exactly as
                the guest would by typing it. Drawn only when there is a venue to send them
                to: a Directions button on a blank venue is a control that cannot act. */}
            {invite?.venue?.trim() ? (
            <Pressable
              onPress={onDirections}
              accessibilityRole="button"
              accessibilityLabel={`Open ${invite.venue} in maps`}
              hitSlop={8}
              style={[s.calendarPill, { borderColor: tokens.base300 }]}
              testID="join-directions"
            >
              <Text style={[s.calendarText, { color: alpha(tokens.baseContent, fade.muted) }]}>
                Directions
              </Text>
            </Pressable>
            ) : null}
            {invite ? (
            <Pressable
              onPress={onAddToCalendar}
              accessibilityRole="button"
              accessibilityLabel="Add this event to your calendar"
              hitSlop={8}
              style={[s.calendarPill, { borderColor: tokens.base300 }]}
              testID="join-add-calendar"
            >
              <Text
                style={[
                  s.calendarText,
                  { color: alpha(tokens.baseContent, fade.muted) },
                ]}
              >
                + Add to calendar
              </Text>
            </Pressable>
            ) : null}
          </View>

          <View style={[s.card, { backgroundColor: tokens.base200, boxShadow: depth.plate }]}>
            {/*
              THE CANVAS COPY, AND THE CONTROL IT WAS STANDING IN FOR (#28).

              "Scanned the QR? Your code is filled in" described a scanner that did not
              exist -- the canvas pre-filled the field and called it a scan. The sentence
              is unchanged, because it is still exactly right once the button beside it
              works; what was missing was the button.

              TYPING STAYS THE PRIMARY PATH. The scan control sits beside the hint rather
              than above the field, and the field is never replaced or hidden -- the issue
              asked for a manual fallback never more than one tap away, and a scanner that
              takes the keyboard away when the camera is refused is exactly the dead end
              this app keeps finding.
            */}
            <View style={s.hintRow}>
              <Text
                style={[s.hint, s.hintText, { color: alpha(tokens.baseContent, fade.body) }]}
              >
                {invite
                  ? 'Scanned the QR? Your code is filled in. Otherwise type it.'
                  : 'The host gives you a six-character code — in a text, an email or a QR at the door.'}
              </Text>
              <Pressable
                onPress={() => setScanning(true)}
                accessibilityRole="button"
                accessibilityLabel="Scan an invitation QR code"
                testID="join-scan"
                hitSlop={8}
                style={[s.scanChip, { borderColor: tokens.base300 }]}
              >
                <Text style={[s.scanText, { color: tokens.accent }]}>Scan</Text>
              </Pressable>
            </View>
            <TextInput
              value={code}
              onChangeText={setCode}
              placeholder="Six-character code, e.g. S7Y9RX"
              placeholderTextColor={alpha(tokens.baseContent, fade.faint)}
              autoCapitalize="characters"
              autoCorrect={false}
              accessibilityLabel="Event code"
              testID="join-code"
              returnKeyType="next"
              /* 'submit' keeps the keyboard UP while focus moves. RN 0.86's default,
                 'blurAndSubmit', drops it and re-raises it for the next field -- a
                 visible flicker on iOS and a focus race on Android. */
              submitBehavior="submit"
              onSubmitEditing={() => nicknameRef.current?.focus()}
              style={[...inputStyle, s.codeInput]}
            />
            <TextInput
              value={nickname}
              onChangeText={setNickname}
              placeholder="Your name, as the room will see it"
              placeholderTextColor={alpha(tokens.baseContent, fade.faint)}
              accessibilityLabel="Nickname"
              testID="join-nickname"
              ref={nicknameRef}
              autoCorrect={false}
              returnKeyType="next"
              submitBehavior="submit"
              onSubmitEditing={() => hostKeyRef.current?.focus()}
              style={[...inputStyle, s.nickInput]}
            />
            {/* OPTIONAL, and last, because almost nobody types in it: at a party of ten
                there is one host and nine guests. It is a plain field rather than a
                separate screen because the host has to join as a guest first anyway --
                there is no auth user to bind a host seat to until the anonymous sign-in
                inside joinAsGuest has run. */}
            <TextInput
              value={hostKey}
              onChangeText={setHostKey}
              placeholder="Host key (optional)"
              placeholderTextColor={alpha(tokens.baseContent, fade.faint)}
              autoCapitalize="characters"
              autoCorrect={false}
              accessibilityLabel="Host key, optional"
              accessibilityHint="Leave empty unless you are running this event."
              testID="join-host-key"
              ref={hostKeyRef}
              /* 'go' and not 'next': this is the LAST field, and the return key has to
                 mean something here because this is where people press it. It is
                 optional, so an empty one submits and joins as a guest -- which
                 tests/e2e/join.spec.ts already pins as correct. Giving the submit to
                 nickname instead would make the host path unreachable from the keyboard,
                 and a host reading a key off a note at a venue is the person most likely
                 to be typing one-handed.

                 submitBehavior is spelled out rather than inherited: 'blurAndSubmit' IS
                 the default, and it is what we want here (the keyboard closes as onJoin
                 runs, revealing the CTA's "You're in" and any toast) -- but a default is
                 invisible in review, which is the whole argument tools/audit-keyboard.mjs
                 makes. Say it. */
              submitBehavior="blurAndSubmit"
              returnKeyType="go"
              onSubmitEditing={onJoin}
              style={[...inputStyle, s.nickInput]}
            />
            <Text
              style={[s.fine, { color: alpha(tokens.baseContent, fade.soft) }]}
            >
              No account, no phone number. Hosts can see nicknames; guests
              can&apos;t see each other.
            </Text>

            {/* THE SUPPLY SIDE'S ONE DOOR, and it is deliberately quiet.
                Nearly everyone arriving here is a guest holding a code, so this must not
                compete with the field above it. But before this link there was no path
                to making an event at all: every event in existence came from someone
                running seed-events.sql with the database password, which is why "where
                is the hostess supposed to get a key to her own party" had no good
                answer. Issue #13.

                An input here was rejected. The fine print directly above is a product
                promise about accounts, and a sign-in field underneath it would make that
                promise read as false. A link keeps it literally true. */}
            {/* THE WAY BACK IN (#17), and it sits here rather than above the field for the
                same reason the create link does: nearly everyone arriving is a guest with a
                code, and this must not compete with that. It draws nothing at all for them.

                For a returning HOST it is the whole screen. The anonymous session persists,
                so she keeps her identity across a restart and loses `event.current` -- and
                until this existed her only route back to a party she created was to
                remember the code she gave her guests. */}
            <MyEventsList hideCurrent />
          {/* Beneath her events, because the list is why a signed-in host opened this screen
              and the account is housekeeping. Draws nothing for a guest, which is nearly
              everyone here -- the fine print below promises exactly that. */}
          <AccountRow />

            <Pressable
              onPress={() => router.push("/create")}
              accessibilityRole="button"
              accessibilityLabel="Create an event you are hosting"
              hitSlop={10}
              testID="join-create-event"
            >
              <Text style={[s.createLink, { color: tokens.primary }]}>
                Running an event? Make one →
              </Text>
            </Pressable>

            {/* HOW IT WORKS (spec 013). Somebody who installed RunIt without an invitation in
                hand -- the first tester who did, on 2026-10-05, was the owner's mother --
                lands here with no code and nothing on screen saying what the app is for. The
                guide already exists (`web/help/index.html`, lane G reads it back), and no
                screen linked to it. It opens in the browser rather than inside the app: it
                is the same page anybody can be sent, and the TestFlight half of it only
                makes sense to somebody who does not have the app yet.

                Real padding, not hitSlop: react-native-web drops hitSlop, which is how the
                hand-rolled report link here spent months under SC 2.5.8 (see ReportLink). */}
            <Pressable
              onPress={() => void Linking.openURL(`${INVITE_ORIGIN}/help/`)}
              accessibilityRole="link"
              accessibilityLabel="How RunIt works, a short guide"
              testID="join-how-it-works"
              style={s.howLink}
            >
              <Text style={[s.howLinkText, { color: alpha(tokens.baseContent, fade.soft) }]}>
                New here? How RunIt works →
              </Text>
            </Pressable>

            {/* THE WAY BACK FOR A HOST ON A DIFFERENT PHONE (#18), and it is a LINK for
                the same reason stated three comments up -- with more force, not less.
                The fine print above is a product promise about accounts. A create link
                under it is survivable; an EMAIL FIELD under it would make that promise
                read as false to every guest who ever looks at this screen, which is
                nearly everyone who opens the app.

                So the whole of sign-in lives one tap away and nothing about it appears
                on the join path. `signin.spec.ts` fails if an email field ever shows up
                here -- that assertion is the only thing keeping the promise. */}
            {/*
              TELLING US SOMETHING IS WRONG, AND IT IS ON THIS SCREEN FOR A REASON (#77).

              The person most worth hearing from is the one who CANNOT GET IN. They never
              reach the chat tab, so a control inside the party is a control they will never
              see -- and "the code would not take" is precisely the report this product has
              been missing. A real party ran on 2026-09-11 and produced ZERO anonymous
              sign-ins; nobody could tell us why, because there was nowhere to.

              Quiet, and below the two links that already live here, for the same reason
              they are quiet: nearly everyone arriving is holding a code that works.

              IT IS `ReportLink` NOW, AND IT WAS HAND-ROLLED HERE FOR MONTHS. Same copy,
              same testID, same a11y label, written out a second time -- and the copy here
              carried no `paddingVertical`, so its whole touch target was a `hitSlop={10}`
              that react-native-web DROPS. On the browser route, which is the route most
              guests now take, the control written for the person who cannot get in was a
              ~18pt text line. `audit:targets` passed it, correctly and uselessly, because
              a declared hitSlop is exactly what it asks for. `inset` defaults to 0 because
              this card already pads its own content.

              `?report=1` IS THE BRIDGE PAGE'S ONLY WAY IN HERE. `web/i/index.html` is a
              static file with no framework; it cannot open a sheet. It links to
              `/join?report=1`, and this is where that becomes one. The screen that owns the
              URL reads the URL -- `ReportLink` takes a boolean and knows nothing about
              routes, or the host console would start answering a join-screen query string
              on all five of its segments.
            */}
            <ReportLink autoOpen={params.report === '1'} />

            {/* AND IT STOPS BEING OFFERED ONCE YOU ARE IN (#80). `AccountRow` renders a few
                lines above this and draws the address you are signed in as, with Sign out
                beside it -- so an unconditional "Sign in" link underneath was not confusing,
                it was false. `MyEventsList` and `AccountRow` both self-hide and these three
                links did not, which is the whole of the bug.

                Found by the owner opening the app and asking why their own parties were
                listed "when no one is signed in". Both halves of that question are this: you
                ARE signed in, anonymously, and this link is what says otherwise.

                NOT hidden when the list above is non-empty, which was the tempting wider
                condition. A host holding events on THIS phone and no address is exactly who
                still needs this -- it is how those events survive a new phone -- and hiding
                it there would take the way back from the person the link was written for.
                The words are wrong for her rather than the link; that half is still open on
                #80 because it is a copy decision, not a code one.

                MUTATION-CHECKED, and it is pinned by tests that already existed: widening
                this to `&& myEvents.length === 0` turns THREE journeys red, including "the
                way in is a quiet link on the join screen, and it leads somewhere" -- because
                the default world lists an event, so the wider condition deletes the only
                route to the sign-in screen in the entire app. */}
            {!accountEmail && (
              <Pressable
                onPress={() => router.push("/signin")}
                accessibilityRole="button"
                /* The label moves with the words rather than staying put. react-native-web
                   forwards `aria-label`, so this one IS reachable -- unlike
                   `accessibilityHint`, which it drops -- and "Sign in to an event you
                   already host" is wrong beside her own list for the same reason the
                   visible copy was. */
                accessibilityLabel={
                  listedAbove
                    ? "Add an email so your parties are not tied to this device"
                    : "Sign in to an event you already host"
                }
                hitSlop={10}
                testID="join-signin"
              >
                <Text style={[s.createLink, { color: alpha(tokens.baseContent, fade.soft) }]}>
                  {/* TWO AUDIENCES, ONE LINK, AND THE WORDS ARE WHAT SEPARATE THEM (#80).

                      Nothing listed: a guest, or a host on a phone that does not know her.
                      "Already running one? Sign in" is exactly right for her, and this is
                      the only route to /signin in the app.

                      Her parties listed: the words contradicted the list directly above
                      them, and the fact that matters went unsaid -- the parties are tied to
                      the DEVICE, not to her. Lose the phone and the list is empty on the
                      next one; the events survive, but only the six-character code or the
                      recovery key finds them.

                      "Keep these" was rejected because "these" points at nothing in the
                      first state. "Add an email to export them" was rejected because
                      PhotosScreen already uses Save for putting a copy on your phone, and
                      this copies nothing at all -- it is about which identity holds the
                      seat. A word that promises a file where there is none is the class of
                      defect #69 was. */}
                  {listedAbove
                    ? "Your parties live on this device →"
                    : "Already running one? Sign in →"}
                </Text>
              </Pressable>
            )}
          </View>

          <Button
            onPress={onJoin}
            testID="join-submit"
            size="lg"
            label={joined ? "You're in ✓" : "Run it"}
          />

          {/* NO CODE? A DEMO PARTY. Drawn only when there is no invitation on screen: somebody
              holding a link has a party to join and this would be a second, competing door.
              It is the whole front door for a visitor from the website, who has no code. */}
          {!invite && !joined && (
            <Button
              onPress={onTryDemo}
              testID="join-try-demo"
              size="md"
              variant="secondary"
              label="No code? Try the demo party"
              accessibilityHint="Joins a shared practice party with a made-up name. No sign-up."
            />
          )}

          {/* join() reports both outcomes through the toast -- the welcome on the
              way to Chat, and "That code doesn't match an event." when it doesn't.
              The guest and host layouts each mount a <Toast>, but /join sits
              outside both, so the rejection message had nowhere to render and a bad
              code failed silently. Mounted here so the failure is visible on the
              screen that causes it. */}
        </ScrollView>

        {/* OUTSIDE the ScrollView on purpose: it is position:'absolute' with a bottom
            offset measured from the screen floor, so inside a scroll container it
            would scroll away from the place it is aligned to. */}
        <Toast />

        {/*
          The sheet is mounted here rather than inside the ScrollView for the same reason
          the Toast is: it covers the screen, and a full-screen Modal nested in a scroll
          container inherits a scrolled coordinate space on web.

          EVERYTHING IT CAN DO ENDS AT THE FIELD. A code closes the sheet, fills the field
          and looks the invitation up -- the same landing a tapped link produces. A refusal
          closes nothing and says what happened, and the way back to typing is always
          drawn.
        */}
        <QrScanner
          visible={scanning}
          onClose={() => setScanning(false)}
          onCode={(scanned) => {
            setScanning(false);
            setCode(scanned);
            setScannedCode(scanned);
            show(`Code ${scanned} scanned.`);
          }}
        />
      </Screen>
    </KeyboardAvoidingView>
  );
}

const s = StyleSheet.create({
  avoid: { flex: 1 },
  hintRow: { flexDirection: "row", alignItems: "center", gap: 12 },
  // The hint keeps the row; the chip keeps its own width. Without the flex the sentence
  // pushes the control off the card on the narrowest phone.
  hintText: { flex: 1 },
  scanChip: {
    borderWidth: border,
    borderRadius: radius.pill,
    paddingHorizontal: 14,
    // 24pt is WCAG 2.2 SC 2.5.8 at Level AA, which is the bar this repo audits against;
    // the 8pt hitSlop above carries it past it.
    minHeight: 32,
    justifyContent: "center",
  },
  scanText: { fontSize: 13 },
  // paddingHorizontal stays on <Screen> rather than moving to the content
  // container: it is the containing block <Toast>'s left/right:20 resolves
  // against, and moving it would widen the toast by 48pt.
  screen: { paddingHorizontal: 24 },
  content: { flexGrow: 1, gap: 28 },
  eyebrow: { ...eyebrow.section, fontSize: 12 },
  title: {
    fontSize: 34,
    fontWeight: weight.semibold,
    letterSpacing: tracking(-0.02, 34),
    lineHeight: 37,
    marginTop: 6,
  },
  subtitle: { fontSize: 15, marginTop: 8 },
  // 13pt of text, under SC 2.5.8's 24 minimum, hence the hitSlop on the Pressable. It
  // has no interactive neighbour, which is the condition under which slop is safe --
  // RN's own docs note slop never extends past the parent and loses to sibling z-order.
  createLink: { fontSize: 13, fontWeight: weight.semibold, marginTop: 10 },
  howLink: { alignSelf: "flex-start", paddingVertical: 10, marginTop: 2 },
  howLinkText: { fontSize: 13, fontWeight: weight.semibold },
  alreadyHere: { fontSize: 13, marginTop: 6 },
  calendarPill: {
    alignSelf: "flex-start",
    marginTop: 10,
    paddingVertical: 6,
    paddingHorizontal: 12,
    borderRadius: radius.pill,
    borderWidth: border,
  },
  calendarText: { fontSize: 13 },
  card: { borderRadius: radius.box, padding: 20, gap: 14 },
  hint: { fontSize: 13 },
  input: {
    height: 48,
    borderRadius: radius.field,
    borderWidth: border,
    paddingHorizontal: 14,
  },
  codeInput: { fontSize: 18, letterSpacing: tracking(0.2, 18) },
  nickInput: { fontSize: 16 },
  fine: { fontSize: 12, lineHeight: 18 },
});
