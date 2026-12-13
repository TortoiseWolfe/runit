-- Executable proof that the row-level security the adapter depends on behaves as
-- SupabaseRepository.ts claims it does.
--
-- WHY THIS EXISTS. Reading a policy tells you what it says; it does not tell you
-- what Postgres does with it. Three of the behaviours below are things no amount
-- of reading would have settled -- most importantly that a guest's UPDATE on
-- `events` returns ZERO ROWS AND NO ERROR, which is the failure shape the whole
-- assertWrote() helper exists to catch.
--
-- HOW TO RUN. Paste into the SQL editor, or via the Supabase MCP execute_sql.
-- It runs entirely inside a DO block and ends by RAISING, so nothing is committed
-- even on success -- the "error" it prints IS the report.
--
-- A THIRD TRAP, and the worst kind: for some time this file DID NOT RUN AT ALL past
-- its folders section. A setup line inserted a photo as the host with no
-- uploaded_by_guest_id, `photos_insert` refused it with 42501 outside any exception
-- handler, and the whole DO block aborted -- so every moderation and invitee assertion
-- below it had never once executed, and one of them held a stale expected value that
-- proved it. Lane E skips without SUPABASE_DB_URL, so a green board said nothing.
-- Anything added here must be RUN, not merely written.
--
-- TWO TRAPS THIS FILE ALREADY FELL INTO, kept as comments so nobody repeats them:
--
--   1. `text[] || 'a literal'` makes Postgres parse the literal as an ARRAY
--      LITERAL and fail with 22P02, inside whatever exception handler you are
--      standing in -- which then reports 22P02 as though the statement under test
--      had raised it. Every append below goes through format().
--
--   2. Putting several assertions in one UNION means they all share one statement
--      snapshot, so a STABLE function cannot see a row a sibling branch inserted.
--      join_event() looked broken and was not. Each step here is its own statement.

do $$
declare
  lst       uuid;
  lst2      uuid;
  mid2      uuid;
  ts        timestamptz;
  guid uuid := '11111111-1111-1111-1111-111111111111';
  huid uuid := '44444444-4444-4444-4444-444444444444';
  eid  uuid := '22222222-2222-2222-2222-222222222222';
  fid  uuid := '33333333-3333-3333-3333-333333333333';
  f2   uuid := '55555555-5555-5555-5555-555555555555';
  n int; g1 uuid; g2 uuid; hid uuid;
  -- moderation fixtures
  buid uuid := '66666666-6666-6666-6666-666666666666';
  eid2 uuid := '77777777-7777-7777-7777-777777777777';
  fid2 uuid := '88888888-8888-8888-8888-888888888888';
  p2   uuid := '99999999-9999-9999-9999-999999999999';
  gb uuid; pho uuid; rep1 uuid; rep2 uuid; who uuid; lbl text; rname text;
  -- create_event fixtures: a founder with no seat anywhere, and the phone she buys next.
  cuid uuid := 'aaaaaaaa-0000-0000-0000-000000000001';
  nuid uuid := 'aaaaaaaa-0000-0000-0000-000000000002';
  ce record; kold text; knew text;
  -- #76: the code of an event she holds no seat at yet, read as a fixture rather than
  -- as a client -- `events_read` correctly shows her nothing there until she joins.
  gcode text;
  myg uuid;
  -- invite_host fixtures: the DJ who gets a seat but never an account.
  muid uuid := 'aaaaaaaa-0000-0000-0000-000000000003';
  iv record;
  -- cap fixtures: a fresh event, the guest who holds a seat, and the one who arrives late.
  auid  uuid := 'cccccccc-0000-0000-0000-000000000002';
  buid2 uuid := 'cccccccc-0000-0000-0000-000000000003';
  zuid  uuid := 'dddddddd-0000-0000-0000-000000000089';
  ce2 record; pin boolean; gcap uuid; filler uuid; i int; bc uuid;
  -- #37 fixtures: the second count, and the seat a guest is promoted into.
  m int; hst uuid;
  -- #50 fixtures: the two photos whose status the TIER decides, not the uploader.
  pho50 uuid := gen_random_uuid(); pho51 uuid := gen_random_uuid();
  -- #40 retention fixture. ITS OWN NAME: `pho` above belongs to the moderation block, and
  -- one DECLARE block cannot hold it twice -- 42601, which is what killed this whole lane.
  spho uuid;
  -- #68 fixtures: the announcement a host takes back, and the run-of-show row whose
  -- deletion must clear the cursor that points at it.
  bdel uuid; sch1 uuid; sch2 uuid; cur uuid;
  -- spec 002: the founder's uid at eid, and the tier to put back.
  fuid uuid; otier text; rtier text;
  -- #19 fixtures: what deletion would destroy, read before it is confirmed.
  imp record;
  -- #41 fixtures: the event whose window is shut, and a photo id to try under it.
  ttlpho uuid; ttlreq uuid;
  out text[] := '{}';
  fails int := 0;

begin
  -- Every assertion records a PASS/FAIL line rather than aborting, so one run
  -- reports everything that is wrong instead of only the first thing.
  insert into auth.users (id, instance_id, aud, role, email, is_anonymous, created_at, updated_at)
  values (guid,'00000000-0000-0000-0000-000000000000','authenticated','authenticated',null,true,now(),now()),
         (huid,'00000000-0000-0000-0000-000000000000','authenticated','authenticated','h@example.test',false,now(),now());
  -- `photo_moderation` IS NAMED, and it has to be. It used to be implied by `tier =
  -- 'event'`, whose `tier_limits.photo_moderation` was true; the flag is a column on
  -- `events` now, defaulting to FALSE, so leaving it out would quietly hand every
  -- assertion below a world where nothing is ever pending -- including the storage
  -- policies that keep an unapproved photo unreadable to the room, which would then
  -- have nothing to gate and would pass having measured nothing.
  insert into public.events (id, code, name, venue, starts_at, timezone, tier, invited_count,
                             photo_moderation)
  values (eid,'TEST01','Verify','Barn',now(),'America/New_York','event',10, true);
  insert into public.folders (id,event_id,name,position) values (fid,eid,'Main',0),(f2,eid,'Second',1);
  insert into public.hosts (event_id, auth_user_id, display_name, role, role_label)
  values (eid, huid, 'Riley', 'host', 'Bride')
  -- CAPTURED HERE, as the owner, because #34 revoked `auth_user_id` from every client
  -- role. The assertion further down used to look this id up by `where auth_user_id =
  -- huid` while standing in `authenticated`, and after #34 that raises 42501 -- aborting
  -- the whole block, which is the exact failure mode this file's header warns about.
  -- The schema was right and the test was wrong.
  returning id into hid;

  -- A second guest, and a SECOND EVENT with its own photo. The second event is not
  -- decoration: it is the only way to test that a report cannot reach across events,
  -- which is the check no INSERT policy could have made.
  insert into auth.users (id, instance_id, aud, role, email, is_anonymous, created_at, updated_at)
  values (buid,'00000000-0000-0000-0000-000000000000','authenticated','authenticated',null,true,now(),now());
  insert into auth.users (id, instance_id, aud, role, email, is_anonymous, created_at, updated_at)
  values (cuid,'00000000-0000-0000-0000-000000000000','authenticated','authenticated',null,true,now(),now()),
         (nuid,'00000000-0000-0000-0000-000000000000','authenticated','authenticated',null,true,now(),now()),
         (muid,'00000000-0000-0000-0000-000000000000','authenticated','authenticated',null,true,now(),now()),
         (auid,'00000000-0000-0000-0000-000000000000','authenticated','authenticated',null,true,now(),now()),
         (buid2,'00000000-0000-0000-0000-000000000000','authenticated','authenticated',null,true,now(),now());
  insert into public.events (id, code, name, venue, starts_at, timezone, tier, invited_count)
  values (eid2,'TEST02','Other','Hall',now(),'America/New_York','event',10);
  insert into public.folders (id,event_id,name,position) values (fid2,eid2,'Main',0);
  insert into public.photos (id,event_id,folder_id,uploaded_by_name,status)
  values (p2,eid2,fid2,'Stranger','approved');

  ------------------------------------------------------------------ AS A GUEST
  perform set_config('request.jwt.claims', json_build_object('sub',guid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  g1 := public.join_event('  test01 ', ' Ada ');
  g2 := public.join_event('TEST01', 'Renamed');
  out := out || format('%s join_event upcases and trims its code', case when g1 is not null then 'PASS' else 'FAIL' end);
  out := out || format('%s join_event is idempotent -- a reinstall reuses the seat', case when g1 = g2 then 'PASS' else 'FAIL' end);

  select count(*) into n from public.events;
  out := out || format('%s events readable once joined (got %s, want 1)', case when n = 1 then 'PASS' else 'FAIL' end, n);

  select count(*) into n from public.guests;
  out := out || format('%s guests returns nothing at all (got %s, want 0)', case when n = 0 then 'PASS' else 'FAIL' end, n);

  out := out || format('%s my_guest_id is the only route to your own id', case when public.my_guest_id(eid) = g1 then 'PASS' else 'FAIL' end);
  out := out || format('%s is_host is false for a plain guest', case when public.is_host(eid) = false then 'PASS' else 'FAIL' end);

  begin
    perform public.join_event('NOPE99','Ada');
    out := out || format('FAIL unknown code raised nothing');
  exception when others then
    out := out || format('%s unknown code raises %s, which is what the adapter matches on', case when sqlstate = 'P0002' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- THE IMPORTANT ONE. Not an error -- zero rows and silence.
  update public.events set active_folder_id = f2 where id = eid;
  get diagnostics n = row_count;
  out := out || format('%s guest UPDATE on events affects %s rows and raises nothing (the silent shape)', case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- The SAME silent shape on a column the grant now reaches. Worth its own line
  -- because the two fail differently: `name` is granted, so the POLICY refuses it and
  -- the result is zero rows; `tier` is not granted, so the GRANT refuses it and the
  -- result is 42501. One table, two refusals, and only one of them is loud.
  update public.events set name = 'Hijacked' where id = eid;
  get diagnostics n = row_count;
  out := out || format('%s guest UPDATE of events.name affects %s rows and raises nothing (want 0)', case when n = 0 then 'PASS' else 'FAIL' end, n);

  ------------------------------------------------------- THE INVITATION (#15)
  -- event_preview is the only read into `events` that does not require membership, so
  -- these run BEFORE the second event is joined and while this guest is a member of
  -- TEST01 only. A preview of TEST02 is the load-bearing case: a non-member gets the
  -- name, which is the entire point, and events_read would have given nothing.
  select count(*) into n from public.event_preview('TEST02');
  out := out || format('%s event_preview returns a NON-MEMBER their invitation (got %s, want 1)', case when n = 1 then 'PASS' else 'FAIL' end, n);

  select name into lbl from public.event_preview('  test02 ');
  out := out || format('%s event_preview upcases and trims its code (got %L)', case when lbl = 'Other' then 'PASS' else 'FAIL' end, lbl);

  -- A miss is zero rows, NOT the P0002 join_event raises. A code that names no event is
  -- an ordinary answer here, and the client renders its fallback rather than a toast.
  begin
    select count(*) into n from public.event_preview('NOPE99');
    out := out || format('%s event_preview misses with %s rows and no exception', case when n = 0 then 'PASS' else 'FAIL' end, n);
  exception when others then
    out := out || format('FAIL event_preview raised on a miss: %s %s', sqlstate, sqlerrm);
  end;

  -- THE PROJECTION IS THE ENFORCEMENT. SECURITY DEFINER bypasses every policy, so the
  -- only thing keeping a headcount out of an invitation is the column list. If someone
  -- widens it to `select e.*`, this is what stops it reaching a phone.
  --
  -- READ FROM pg_proc, NOT information_schema.columns. The obvious version of this
  -- check queried information_schema for a table named 'event_preview' and got zero
  -- rows -- because a function is not a table, so it found nothing, subtracted nothing
  -- and reported PASS. An assertion that passes having measured nothing is worse than
  -- no assertion, so this counts the OUT parameters, which is where a `returns table`
  -- signature actually lives.
  select count(*) into n from pg_proc pr
   where pr.pronamespace = 'public'::regnamespace and pr.proname = 'event_preview';
  out := out || format('%s event_preview exists to be inspected at all (got %s, want 1)', case when n = 1 then 'PASS' else 'FAIL' end, n);

  select count(*) into n
    from pg_proc pr, unnest(pr.proargnames) as arg
   where pr.pronamespace = 'public'::regnamespace and pr.proname = 'event_preview'
     and arg in ('tier','guest_count','invited_count','active_folder_id','now_schedule_item_id');
  out := out || format('%s event_preview withholds tier and every count (leaked %s, want 0)', case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- `status` IS NO LONGER NAMED HERE (#50). It is not in the INSERT column grant, so
  -- naming it is refused outright; the trigger decides it from `events.photo_moderation`.
  begin
    insert into public.photos (id,event_id,folder_id,uploaded_by_guest_id,uploaded_by_name,hue,storage_path)
    values (pho50, eid, fid, public.my_guest_id(eid), 'Ada', 120, eid||'/own.jpg');
    out := out || format('PASS guest may insert a photo as themselves');
  exception when others then
    out := out || format('FAIL guest could not insert own photo: %s %s', sqlstate, sqlerrm);
  end;

  begin
    insert into public.photos (id,event_id,folder_id,uploaded_by_guest_id,uploaded_by_name,hue,storage_path)
    values (gen_random_uuid(), eid, fid, gen_random_uuid(), 'NotAda', 9, eid||'/other.jpg');
    out := out || format('FAIL guest inserted a photo attributed to someone else');
  exception when others then
    out := out || format('%s guest cannot insert as another guest (%s)', case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- ==================================================================
  -- A GUEST NEEDS A NAME (#66)
  -- ==================================================================
  --
  -- `guests.nickname` is `text not null` and `''` SATISFIES THAT, so `join_event` inserted
  -- `btrim(p_nickname)` and a guest walked in with a blank space where their name goes --
  -- denormalised onto every song request and photo they sent for the rest of the night.
  -- The one control that could fix it was drawn only when the nickname was non-empty, so
  -- it was missing for exactly those people.
  --
  -- `set_nickname` has always refused this. Its comment claimed `join_event` "would have
  -- refused it too", which was false until now. THESE ASSERTIONS ARE WHAT MAKES THE COMMENT
  -- TRUE, and they are here rather than in a journey because a client guard is bypassed by
  -- the second caller.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',nuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    perform public.join_event('TEST01', '   ');
    out := out || format('FAIL a guest joined with a blank nickname');
  exception when others then
    out := out || format('%s join_event refuses an empty nickname (%s)',
                         case when sqlstate = '22023' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- AND THE SAME CAP AS `set_nickname`, or a name too long for the header could walk in
  -- through the door and then be impossible to change: the only route to editing it would
  -- refuse the value already stored.
  begin
    perform public.join_event('TEST01', repeat('A', 41));
    out := out || format('FAIL a guest joined with a 41-character nickname');
  exception when others then
    out := out || format('%s join_event caps a nickname at 40, as set_nickname does (%s)',
                         case when sqlstate = '22023' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- AND A REAL NAME STILL GETS IN, which is the clause that stops the two above passing on
  -- a function that refuses everything.
  begin
    perform public.join_event('TEST01', '  Wren  ');
    out := out || format('PASS join_event still admits a real name');
  exception when others then
    out := out || format('FAIL a real name was refused: %s %s', sqlstate, sqlerrm);
  end;
  execute 'reset role';
  select count(*) into n from public.guests g
   where g.event_id = eid and g.auth_user_id = nuid and g.nickname = 'Wren';
  out := out || format('%s ...and stored it trimmed (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  -- PUT THE WORLD BACK. This block joined a seat and switched identity; everything below
  -- was written standing as `guid` and counting the seats that existed before it ran. A
  -- test that leaves state is a test that breaks the next one, which is how the #31 abort
  -- went unnoticed for a week.
  delete from public.guests g where g.event_id = eid and g.auth_user_id = nuid;
  perform set_config('request.jwt.claims', json_build_object('sub',guid,'role','authenticated')::text, true);
  execute 'set local role authenticated';


  -- ==================================================================
  -- THE UPLOADER DOES NOT GET A VOTE ON `status` (#50)
  -- ==================================================================
  -- Moderation was decided in the CLIENT, from its own entitlements, and nothing
  -- server-side constrained the column. Any client holding the app's public key could file
  -- a photo already `approved` and skip the queue a paid tier sells.
  select p.status into lbl from public.photos p where p.id = pho50;
  out := out || format('%s a moderated EVENT files an upload as pending, whatever the client wanted (%s)',
                       case when lbl = 'pending' then 'PASS' else 'FAIL' end, coalesce(lbl,'null'));

  -- THE LOAD-BEARING ONE. Not "the trigger overrode it" -- the column cannot be named at
  -- all, so a forged status is refused before any trigger runs.
  begin
    insert into public.photos (id,event_id,folder_id,uploaded_by_guest_id,uploaded_by_name,hue,storage_path,status)
    values (gen_random_uuid(), eid, fid, public.my_guest_id(eid), 'Ada', 7, eid||'/forged.jpg', 'approved');
    out := out || format('FAIL a guest set status=approved and skipped the queue');
  exception when others then
    out := out || format('%s a guest cannot name status at all (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- And the trigger READS THE EVENT rather than hardcoding an answer: with the switch off
  -- the same upload is visible immediately, which is a different promise to the guest.
  --
  -- THIS USED TO FLIP `tier`, and the change of axis is the whole point of the arc. The
  -- tier stays exactly where it is here -- `event`, untouched, asserted below -- and the
  -- behaviour still changes, which is the thing that was impossible before: on
  -- `house_party`, the only tier `create_event` mints, a guest's photo went onto every
  -- screen in the room and no host could stop it at any price, because the gate was
  -- behind a purchase path that does not exist (#30).
  execute 'reset role';
  update public.events set photo_moderation = false where id = eid;
  perform set_config('request.jwt.claims', json_build_object('sub',guid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    insert into public.photos (id,event_id,folder_id,uploaded_by_guest_id,uploaded_by_name,hue,storage_path)
    -- f2, not fid: an assertion further down counts photos in `fid` and expects exactly the
    -- one Ada uploaded. A second row there would break a check about something else.
    values (pho51, eid, f2, public.my_guest_id(eid), 'Ada', 121, eid||'/free.jpg');
  exception when others then
    out := out || format('FAIL an unmoderated upload was refused: %s %s', sqlstate, sqlerrm);
  end;
  execute 'reset role';
  select p.status into lbl from public.photos p where p.id = pho51;
  out := out || format('%s an unmoderated EVENT files the same upload as approved (%s)',
                       case when lbl = 'approved' then 'PASS' else 'FAIL' end, coalesce(lbl,'null'));
  -- THE TIER DID NOT MOVE, and saying so out loud is what makes the pair above a test of
  -- the new axis rather than of the old one wearing a new column name.
  select e.tier into lbl from public.events e where e.id = eid;
  out := out || format('%s ...on the SAME tier, which never changed (%s, want event)',
                       case when lbl = 'event' then 'PASS' else 'FAIL' end, coalesce(lbl,'null'));

  -- APPROVAL IS NOT SOMETHING A TIER SELLS ANY MORE, so the column that sold it is gone.
  -- A live run is the only thing that can see production still carrying it: the migration
  -- is the committed truth and the database is what actually answers.
  select count(*) into n from information_schema.columns
   where table_schema = 'public' and table_name = 'tier_limits' and column_name = 'photo_moderation';
  out := out || format('%s tier_limits no longer carries photo_moderation (got %s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);
  select count(*) into n from information_schema.columns
   where table_schema = 'public' and table_name = 'events' and column_name = 'photo_moderation';
  out := out || format('%s events carries it instead (got %s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  -- A GUEST CANNOT TURN IT OFF, and the shape of the refusal is the interesting part.
  -- `photo_moderation` is in the grant to `authenticated` -- it has to be, a host holds no
  -- other role -- so a guest naming it gets no 42501. `events_host_update` matches her on
  -- nothing instead, so the statement affects ZERO ROWS and raises nothing at all. That is
  -- the silent shape `SupabaseRepository.assertWrote` exists for, and the reason
  -- `setPhotoModeration` calls it.
  update public.events set photo_moderation = true where id = eid;
  perform set_config('request.jwt.claims', json_build_object('sub',guid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  update public.events set photo_moderation = false where id = eid;
  get diagnostics n = row_count;
  out := out || format('%s a guest turning approval off affects %s rows, silently (want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);
  execute 'reset role';
  select e.photo_moderation::text into lbl from public.events e where e.id = eid;
  out := out || format('%s ...and the switch is still on (%s, want true)',
                       case when lbl = 'true' then 'PASS' else 'FAIL' end, coalesce(lbl,'null'));
  perform set_config('request.jwt.claims', json_build_object('sub',guid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  ------------------------------------------------------------------- AS A HOST
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',huid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  out := out || format('%s is_host is true for the bound host row', case when public.is_host(eid) then 'PASS' else 'FAIL' end);

  update public.events set active_folder_id = f2 where id = eid;
  get diagnostics n = row_count;
  out := out || format('%s host UPDATE of active_folder_id affects %s rows (want 1)', case when n = 1 then 'PASS' else 'FAIL' end, n);

  begin
    update public.events set tier = 'venue' where id = eid;
    out := out || format('FAIL host changed tier -- the column grant is not holding');
  exception when others then
    out := out || format('%s host cannot change tier, column grant holds (%s)', case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  ------------------------------------------------- THE EVENT'S OWN DETAILS (#14)
  -- The five columns beyond active_folder_id. Until this grant existed an event was
  -- immutable from the moment the seed ran -- reported from a phone as "who set the
  -- date and where". All five in ONE statement, because that is how the adapter sends
  -- them and because a named-column grant fails the WHOLE statement on one stray key.
  update public.events
     set name = 'Verify, renamed', venue = 'The other barn',
         starts_at = now() + interval '1 day', timezone = 'Europe/London',
         doors_label = 'Doors 8:00 PM'
   where id = eid;
  get diagnostics n = row_count;
  out := out || format('%s host UPDATE of name/venue/starts_at/timezone/doors_label affects %s rows (want 1)', case when n = 1 then 'PASS' else 'FAIL' end, n);

  -- THE SAFETY SWITCH, on the same footing as the description above it: in the column
  -- grant, so a host may write it, and inside `events_host_update`, so only a host may.
  -- On its own statement rather than folded into the five above, because that is how
  -- `setPhotoModeration` sends it -- one bit, taking effect on the next upload, with no
  -- half-typed venue riding along to every phone in the room.
  update public.events set photo_moderation = false where id = eid;
  get diagnostics n = row_count;
  out := out || format('%s host UPDATE of photo_moderation affects %s rows (want 1)', case when n = 1 then 'PASS' else 'FAIL' end, n);
  update public.events set photo_moderation = true where id = eid;

  -- NEW, and it should have existed all along: init.sql names code-hijacking as half
  -- the reason the column grant exists, and nothing asserted it. `code` is the join
  -- credential -- a host who could rewrite it could point their own event's code at
  -- somebody else's guests.
  begin
    update public.events set code = 'STOLEN' where id = eid;
    out := out || format('FAIL host rewrote the join code -- the column grant is not holding');
  exception when others then
    out := out || format('%s host cannot change code, column grant holds (%s)', case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- The cursor stays out too. It is written only inside start_schedule_item(), which
  -- carries the would_rewind guard; a grant here would be a second route around it.
  begin
    update public.events set now_schedule_item_id = null where id = eid;
    out := out || format('FAIL host wrote the run-of-show cursor directly, bypassing the rewind guard');
  exception when others then
    out := out || format('%s host cannot write now_schedule_item_id directly (%s)', case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  ------------------------------------------------------- FOLDERS CANNOT BE DELETED
  -- Regression guard for a bug that shipped: folders_write was `for all`, which includes
  -- DELETE, and photos.folder_id cascades from folders. One SDK call destroyed every
  -- photo row under a folder and stranded every byte in the bucket, unreachable forever
  -- because storage_path was the only thing that could name it.
  --
  -- THIS FILE DID NOT RUN, AND THAT IS THE FINDING. A setup line stood here inserting a
  -- photo as the HOST with no uploaded_by_guest_id. `photos_insert` checks
  -- `uploaded_by_guest_id = my_guest_id(event_id)`, and a host who never joined has no
  -- guests row -- so it raised 42501, outside any exception handler, and aborted the
  -- whole DO block. Every assertion below it had never executed once. Lane E skips
  -- without SUPABASE_DB_URL, so nothing said so.
  --
  -- It was also redundant: the guest inserted a photo under this same folder further up,
  -- which is the row the count below actually finds. Had the insert ever worked, the
  -- count would have been 2 and this assertion would have FAILED. Removing it is the fix.
  delete from public.folders where id = fid;
  get diagnostics n = row_count;
  out := out || format('%s host DELETE on folders affects %s rows (want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- The guest's own.jpg, inserted before the role switch. One row, still nameable.
  select count(*) into n from public.photos where folder_id = fid;
  out := out || format('%s the photo row survives, so its bytes stay nameable (%s)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  insert into public.folders (id, event_id, name, position)
  values (gen_random_uuid(), eid, 'Added by host', 9);
  get diagnostics n = row_count;
  out := out || format('%s a host can still ADD a folder (%s)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  ------------------------------------------------------------------ THE GUEST LIST
  -- invitees holds OTHER PEOPLE'S email addresses, uploaded by a host before those
  -- people have consented to anything. It is the strictest table here, and these
  -- assertions are what make "hosts only" a checked property rather than a comment.
  insert into public.invitees (event_id, email, display_name)
  values (eid, 'sam@example.test', 'Sam');
  out := out || format('PASS a host can add an invitee');

  select invited_count into n from public.events where id = eid;
  out := out || format('%s invited_count folds from the list (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  begin
    insert into public.invitees (event_id, email) values (eid, 'SAM@example.test');
    out := out || format('FAIL the same address in another case was accepted');
  exception when unique_violation then
    out := out || format('PASS one address per event, case-insensitively');
  end;

  -- #25. THE DELETE ARM OF THE FOLD, which had never executed: `after insert or delete`
  -- has only ever been exercised on insert, so half that trigger was unverified.
  -- Removing someone strands nothing -- no bytes hang off an invitee -- which is why
  -- DELETE is granted here and on no other table.
  delete from public.invitees where event_id = eid and lower(email) = 'sam@example.test';
  get diagnostics n = row_count;
  out := out || format('%s a host can delete an invitee (%s row, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);
  select invited_count into n from public.events where id = eid;
  out := out || format('%s and the count folds back DOWN (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- Re-add one so the column-grant assertions below have a row to work on.
  insert into public.invitees (event_id, email, display_name)
  values (eid, 'sam@example.test', 'Sam');

  -- THE COLUMN GRANT, which this table never had. A policy says WHO may write; without a
  -- grant a host could also rewrite `email` (re-pointing an invitation at a different
  -- person) or `joined_guest_id` (claiming an arrival that never happened).
  update public.invitees set display_name = 'Samantha'
   where event_id = eid and lower(email) = 'sam@example.test';
  get diagnostics n = row_count;
  out := out || format('%s a host can correct a display name (%s row, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);
  begin
    update public.invitees set invited_at = now() where event_id = eid;
    out := out || format('FAIL a client marked someone as invited, and nothing sends');
  exception when others then
    -- `invited_at` is the flag separating "on the list" from "was emailed". Nothing may
    -- set it until something actually sends -- least of all a client, which cannot.
    out := out || format('%s a client cannot set invited_at (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;
  begin
    update public.invitees set joined_guest_id = gen_random_uuid() where event_id = eid;
    out := out || format('FAIL a host forged an arrival');
  exception when others then
    out := out || format('%s a client cannot forge joined_guest_id (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- ======================================================================
  -- #60: a contact is usually a PHONE NUMBER, and sending finally has a writer
  -- ======================================================================

  -- The check constraint. `email` stopped being `not null` so an address book could be
  -- imported at all; without this a row could be a name with no way to reach anybody, and
  -- `invited_count` would be counting nothing.
  begin
    insert into public.invitees (event_id, display_name) values (eid, 'Nobody');
    out := out || format('FAIL an invitee with no email and no phone was accepted');
  exception when check_violation then
    out := out || format('PASS an invitee must carry an email or a phone (23514)');
  end;

  -- A phone with no email, which is what a picked contact usually is.
  insert into public.invitees (event_id, phone, display_name)
  values (eid, '(555) 010-1234', 'Aunt Sam');
  out := out || format('PASS a host can add a phone-only invitee');

  -- THE PARTIAL INDEX, and the reason it is partial. A non-partial unique index over an
  -- expression of a nullable column behaves differently per engine; more importantly a
  -- SECOND phone-only row must not collide with the first on a NULL email.
  insert into public.invitees (event_id, phone, display_name)
  values (eid, '555-010-5678', 'Uncle Ray');
  out := out || format('PASS two phone-only invitees do not collide on a null email');

  -- `phone_key` folds one person's three saved formats to one row.
  begin
    insert into public.invitees (event_id, phone) values (eid, '+1 (555) 010-1234');
    out := out || format('FAIL one person was added twice under two phone formats');
  exception when unique_violation then
    out := out || format('PASS phone_key folds +1 (555) 010-1234 onto 555-010-1234 (23505)');
  end;

  out := out || format('%s phone_key keeps only the last ten digits',
                       case when public.phone_key('+1 (555) 010-1234') = '5550101234'
                            then 'PASS' else 'FAIL' end);

  -- The email index is still case-insensitive AND still partial, so phone-only rows above
  -- did not consume it.
  begin
    insert into public.invitees (event_id, email) values (eid, 'SAM@example.test');
    out := out || format('FAIL a duplicate address survived the partial email index');
  exception when unique_violation then
    out := out || format('PASS the email index is still case-insensitive alongside phones');
  end;

  -- MARK_INVITED. `invited_at` is revoked from every client role -- asserted above -- so
  -- this definer function is its only writer. A definer runs as the OWNER, which means its
  -- own is_host check is the ONLY thing scoping it: without that, any signed-in host could
  -- stamp any event's guest list.
  select count(*) into n from public.invitees where event_id = eid and invited_at is not null;
  out := out || format('%s nobody is marked invited before sending (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  select public.mark_invited(eid, array(select id from public.invitees where event_id = eid))
    into n;
  out := out || format('%s mark_invited stamps the list it was given (%s rows)',
                       case when n = 3 then 'PASS' else 'FAIL' end, n);

  select count(*) into n from public.invitees where event_id = eid and invited_at is null;
  out := out || format('%s and none are left unstamped (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- IDEMPOTENT BY coalesce: re-sending keeps the FIRST time, because the honest answer to
  -- "when was this person invited" is the first time, and a host adding one late name must
  -- not restamp the thirty who already went out.
  select min(invited_at) into ts from public.invitees where event_id = eid;
  perform pg_sleep(0.01);
  perform public.mark_invited(eid, array(select id from public.invitees where event_id = eid));
  out := out || format('%s re-sending keeps the original timestamp',
                       case when (select min(invited_at) from public.invitees where event_id = eid) = ts
                            then 'PASS' else 'FAIL' end);

  -- THE LOAD-BEARING ONE. A host of THIS event calling it against ANOTHER event.
  begin
    perform public.mark_invited(eid2, array[gen_random_uuid()]);
    out := out || format('FAIL a host stamped an event that is not theirs');
  exception when others then
    out := out || format('%s mark_invited refuses a host of another event (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- ======================================================================
  -- #59: a guest list that outlives the event, and is nobody else's
  -- ======================================================================

  -- Saving what is already on the event, which is how a first list comes to exist.
  select public.save_guest_list(eid, 'Family') into lst;
  out := out || format('%s save_guest_list returns a list', case when lst is not null then 'PASS' else 'FAIL' end);

  select count(*) into n from public.guest_list_members where list_id = lst;
  out := out || format('%s and it copied the event roster into it (%s, want 3)',
                       case when n = 3 then 'PASS' else 'FAIL' end, n);

  -- Saving twice MERGES rather than erroring at somebody who just added a name.
  select count(*) into n from public.guest_lists where owner = huid;
  out := out || format('%s saving twice keeps one list (%s, want 1)',
                       case when (select count(*) from public.guest_lists where owner = huid) = 1
                            then 'PASS' else 'FAIL' end, n);

  -- ATTACH BY COPY. The rows land in `invitees`, so the event's roster is a record of what
  -- it WAS rather than a pointer at a list that will move next March.
  delete from public.invitees where event_id = eid;
  select public.attach_guest_list(eid, lst) into n;
  out := out || format('%s attaching a list copies its members in (%s, want 3)',
                       case when n = 3 then 'PASS' else 'FAIL' end, n);

  -- And attaching twice adds nobody, because `invitees`' own partial unique indexes
  -- deduplicate the copy for free.
  select public.attach_guest_list(eid, lst) into n;
  out := out || format('%s attaching the same list again adds nobody (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- SPEC 008: A SUBSET. Two of the three members chosen; exactly two land. Then the third
  -- alone, which is the "switched off this time, still on the list" case coming back later.
  delete from public.invitees where event_id = eid;
  select public.attach_guest_list(eid, lst,
           (select array_agg(id) from (select id from public.guest_list_members
                                        where list_id = lst order by created_at, id limit 2) two))
    into n;
  out := out || format('%s attaching a chosen subset adds only those (%s, want 2)',
                       case when n = 2 then 'PASS' else 'FAIL' end, n);
  select count(*) into n from public.guest_list_members where list_id = lst;
  out := out || format('%s and switching someone off leaves the list itself whole (%s, want 3)',
                       case when n = 3 then 'PASS' else 'FAIL' end, n);

  -- AN ID FROM SOMEBODY ELSE'S LIST MATCHES NOTHING. Seeded without RLS as another owner's
  -- list, then named in p_member_ids against OUR list: the list_id clause must still hold.
  execute 'reset role';
  insert into public.guest_lists (id, owner, name) values (gen_random_uuid(), guid, 'Not yours')
  returning id into lst2;
  insert into public.guest_list_members (list_id, email) values (lst2, 'stranger@example.test')
  returning id into mid2;
  perform set_config('request.jwt.claims', json_build_object('sub',huid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  select public.attach_guest_list(eid, lst, array[mid2]) into n;
  out := out || format('%s a member id from another owner''s list attaches nobody (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- PUT THE WORLD BACK for what follows: the other owner's list goes, and the event gets its
  -- whole roster again, because the forget assertions below count the copies on the event.
  execute 'reset role';
  delete from public.guest_lists where id = lst2;
  perform set_config('request.jwt.claims', json_build_object('sub',huid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  delete from public.invitees where event_id = eid;
  select public.attach_guest_list(eid, lst) into n;

  -- FORGET. The question #59 was filed asking: a persistent address book of people who
  -- never heard of RunIt has to honour "delete me", and it must reach the copies too.
  select public.forget_person(null, '(555) 010-1234') into n;
  out := out || format('%s forget_person removes them from the list AND the event (%s, want 2)',
                       case when n = 2 then 'PASS' else 'FAIL' end, n);

  select count(*) into n from public.guest_list_members
   where list_id = lst and public.phone_key(phone) = '5550101234';
  out := out || format('%s and they are really gone from the saved list (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  begin
    perform public.forget_person(null, null);
    out := out || format('FAIL forget_person accepted neither an email nor a phone');
  exception when others then
    out := out || format('%s forget_person needs something to match on (%s)',
                         case when sqlstate = '22023' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- FORGET IS SCOPED BY A WHERE CLAUSE, NOT BY AN EXCEPTION, which is the shape most worth
  -- pinning: it does not refuse out-of-scope rows, it silently does not match them. So the
  -- only way to know it is scoped is to put a row OUTSIDE the scope and count.
  --
  -- TEST02 belongs to another host. A person on ITS roster must survive a forget run by us.
  -- SEEDED WITHOUT RLS, and this is the second time this file has taught the same lesson.
  -- The first attempt inserted it while standing as the host of `eid`, so
  -- `invitees_host_insert` refused it with 42501 -- OUTSIDE an exception handler, which
  -- aborts the whole DO block and produces no report at all. That is issue #31's exact
  -- shape, and the header of this file already describes it.
  execute 'reset role';
  insert into public.invitees (event_id, phone, display_name)
  values (eid2, '(555) 010-7777', 'Someone Elses Guest');
  perform set_config('request.jwt.claims', json_build_object('sub',huid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  select public.forget_person(null, '555-010-7777') into n;
  out := out || format('%s forget_person matches nothing outside what you own or host (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);
  -- COUNTED WITHOUT RLS, because standing as this host the other event's rows are
  -- INVISIBLE rather than absent -- `invitees_host_read` is scoped by `is_host`, and this
  -- file already asserts exactly that a few lines below. Counting under RLS returned 0 and
  -- would have "proved" the row was deleted when it was merely hidden, which is the most
  -- flattering possible way for this assertion to be wrong.
  execute 'reset role';
  select count(*) into n from public.invitees
   where event_id = eid2 and public.phone_key(phone) = '5550107777';
  perform set_config('request.jwt.claims', json_build_object('sub',huid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  out := out || format('%s and the other event still has them (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  -- A HOST OF ANOTHER EVENT CANNOT ATTACH HER OWN LIST TO IT. Both halves are checked
  -- inside the definer, and neither implies the other -- skipping the event half would let
  -- anyone read their address book into somebody else's party.
  begin
    perform public.attach_guest_list(eid2, lst);
    out := out || format('FAIL a list was attached to an event that is not theirs');
  exception when others then
    out := out || format('%s attach_guest_list refuses an event you do not host (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- CROSS-EVENT ISOLATION. `is_host(event_id)` scopes all four policies, and nothing had
  -- ever tested that the scoping actually holds. TEST02 belongs to nobody here.
  select count(*) into n from public.invitees i where i.event_id = eid2;
  out := out || format('%s a host reads %s invitees of an event that is not theirs (want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- Back to the guest identity to prove the list is invisible to them.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',guid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  select count(*) into n from public.invitees;
  out := out || format('%s a guest sees %s invitees (want 0 -- the list is not readable)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  begin
    insert into public.invitees (event_id, email) values (eid, 'sneaky@example.test');
    out := out || format('FAIL a guest added someone to the list');
  exception when others then
    out := out || format('%s a guest cannot add an invitee (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  ------------------------------------------------------- MODERATION (guideline 1.2)
  -- Bo joins and uploads; Ada is the one who reports. Two distinct guests, because
  -- "a guest sees only their OWN reports" is not testable with one.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',buid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  gb := public.join_event('TEST01', 'Bo');
  -- NO `status` (#50): a client cannot name the column, and the trigger files this as
  -- `pending` because TEST01 is on the `event` tier. The reports below are about a photo
  -- being REPORTABLE, not about it being visible, so pending is fine -- and a fixture that
  -- had to forge `approved` would be testing a state no guest can actually create.
  insert into public.photos (event_id, folder_id, uploaded_by_guest_id, uploaded_by_name)
  values (eid, fid, gb, 'Bo') returning id into pho;

  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',guid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  rep1 := public.file_report(eid, 'photo', pho, 'nudity', 'not ok');
  out := out || format('%s a guest can file a report', case when rep1 is not null then 'PASS' else 'FAIL' end);

  rep2 := public.file_report(eid, 'photo', pho, 'nudity', 'again');
  out := out || format('%s re-reporting the same thing is a no-op, not an error (got %s)',
                       case when rep2 is null then 'PASS' else 'FAIL' end, coalesce(rep2::text,'null'));

  select reporter_name, subject_label into rname, lbl from public.reports where id = rep1;
  -- 'Renamed', not 'Ada', and the difference is the assertion. This guest joined twice
  -- --  once as Ada, once as Renamed -- to prove join_event is idempotent, and the second
  -- join updated the nickname on the same row. So the CURRENT nickname is Renamed, and
  -- file_report reading it off the guests row is exactly the server-side derivation this
  -- line is testing. It expected 'Ada' until this file first ran to completion, because
  -- an abort further up meant it had never executed.
  out := out || format('%s reporter_name is derived server-side, from the guest row as it stands now (got %s, want Renamed)',
                       case when rname = 'Renamed' then 'PASS' else 'FAIL' end, coalesce(rname,'null'));
  out := out || format('%s subject_label is derived server-side (got %s)',
                       case when lbl = 'Photo from Bo' then 'PASS' else 'FAIL' end, coalesce(lbl,'null'));

  begin
    perform public.file_report(eid, 'photo', p2, 'spam', '');
    out := out || 'FAIL a report reached a photo in ANOTHER event';
  exception when others then
    out := out || format('%s a report cannot name a subject outside its event (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  begin
    perform public.file_report(eid, 'guest', g1, 'spam', '');
    out := out || 'FAIL a guest reported themselves';
  exception when others then
    out := out || format('%s a guest cannot report themselves (%s)',
                         case when sqlstate = '22023' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  begin
    insert into public.reports (event_id, reporter_guest_id, reporter_name, subject_kind,
                                subject_photo_id, subject_label, reason)
    values (eid, g1, 'Somebody Else', 'photo', pho, 'forged', 'hate');
    out := out || 'FAIL a guest inserted a report directly, bypassing file_report';
  exception when others then
    out := out || format('%s reports cannot be inserted directly (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- Blocks
  insert into public.guest_blocks (event_id, blocker_guest_id, blocked_guest_id)
  values (eid, g1, gb);
  select count(*) into n from public.guest_blocks;
  out := out || format('%s a guest sees their own block (got %s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  begin
    insert into public.guest_blocks (event_id, blocker_guest_id, blocked_guest_id)
    values (eid, g1, g1);
    out := out || 'FAIL a guest blocked themselves';
  exception when others then
    out := out || format('%s a guest cannot block themselves (%s)',
                         case when sqlstate in ('23514','42501') then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- Bo's side: cannot see Ada's report, cannot see Ada's block.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',buid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  select count(*) into n from public.reports;
  out := out || format('%s a guest cannot read another guest''s report (got %s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);
  select count(*) into n from public.guest_blocks;
  out := out || format('%s blocks are private to the blocker (got %s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- ==================================================================
  -- STORAGE (#10) -- the three policies nothing had ever asserted
  -- ==================================================================
  --
  -- `event_photos_select` has been correct since the migration landed and had NEVER been
  -- exercised by anything. It is what keeps a photo awaiting approval unreadable to the
  -- room, so the photo read-back rests entirely on it.
  --
  -- Objects are inserted directly as the OWNER here. Only `bucket_id` and `name` matter;
  -- everything else on storage.objects is nullable or defaulted.
  execute 'reset role';
  -- INSERT THEN APPROVE (#50). `status` on insert is the tier's answer for everybody now,
  -- so an approved photo is made the way the product makes one: a host moderates it. The
  -- trigger is `before insert` only and `photos_moderate` already restricts UPDATE to
  -- hosts, so this is the same path the console uses.
  insert into public.photos (id, event_id, folder_id, uploaded_by_guest_id, uploaded_by_name,
                             hue, storage_path, thumb_path)
  values (gen_random_uuid(), eid, fid, gb, 'Bo', 11,
          eid || '/appr.jpg', eid || '/appr_t.jpg'),
         (gen_random_uuid(), eid, fid, g1, 'Renamed', 12,
          eid || '/pend.jpg', eid || '/pend_t.jpg');
  update public.photos set status = 'approved' where storage_path = eid || '/appr.jpg';
  insert into storage.objects (bucket_id, name) values
    ('event-photos', eid || '/appr.jpg'), ('event-photos', eid || '/appr_t.jpg'),
    ('event-photos', eid || '/pend.jpg'), ('event-photos', eid || '/pend_t.jpg');

  -- The guest who UPLOADED the pending one (g1 is Renamed's seat).
  perform set_config('request.jwt.claims', json_build_object('sub',guid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  select count(*) into n from storage.objects o where o.name = eid || '/appr.jpg';
  out := out || format('%s a guest can read an APPROVED photo object (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);
  -- THE THUMBNAIL, which only the widened policy admits. Before it, the 400px object
  -- every screen actually renders was unreadable to everyone, including its uploader.
  select count(*) into n from storage.objects o where o.name = eid || '/appr_t.jpg';
  out := out || format('%s ...and its THUMBNAIL (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);
  select count(*) into n from storage.objects o where o.name = eid || '/pend.jpg';
  out := out || format('%s a guest can read their OWN pending photo (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  -- A DIFFERENT guest. Approval is what admits the room, and it gates both objects.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',buid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  select count(*) into n from storage.objects o where o.name = eid || '/pend.jpg';
  out := out || format('%s another guest CANNOT read a pending photo (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);
  select count(*) into n from storage.objects o where o.name = eid || '/pend_t.jpg';
  out := out || format('%s nor its thumbnail -- approval gates BOTH objects (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',huid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  select count(*) into n from storage.objects o where o.name like eid || '/%';
  out := out || format('%s a host reads every object in her event (%s, want 4)',
                       case when n = 4 then 'PASS' else 'FAIL' end, n);

  -- DELETE IS BLOCKED FOR EVERYONE AT THE SQL LAYER, before RLS is consulted --
  -- `storage.protect_delete()` raises 42501 on any direct delete. That is worth asserting
  -- because it settles how the retention sweep must eventually be built: through the
  -- Storage API with a service role, never with SQL.
  begin
    delete from storage.objects where name = eid || '/appr.jpg';
    out := out || format('FAIL a direct SQL delete removed bytes');
  exception when others then
    out := out || format('%s not even a host deletes bytes in SQL -- storage.protect_delete (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;
  execute 'reset role';

  -- The host's queue, and the audit trail.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',huid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  select count(*) into n from public.reports;
  out := out || format('%s a host reads the whole report queue (got %s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  select count(*) into n from public.guest_blocks;
  out := out || format('%s not even a host reads blocks (got %s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  begin
    update public.reports set reason = 'spam' where id = rep1;
    out := out || 'FAIL a host rewrote the reason on a report';
  exception when others then
    out := out || format('%s a host cannot edit the evidence (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  update public.reports set resolved_at = now(), resolution = 'removed' where id = rep1;
  select resolved_by_host_id into who from public.reports where id = rep1;
  out := out || format('%s resolving stamps the acting host from auth.uid() (got %s)',
                       case when who = hid then 'PASS' else 'FAIL' end,
                       coalesce(who::text,'null'));

  -- And the guest still cannot close their own complaint.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',guid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  update public.reports set resolved_at = null, resolution = null where id = rep1;
  get diagnostics n = row_count;
  out := out || format('%s a guest resolving affects zero rows, silently (got %s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  --------------------------------------------- MAKING AN EVENT (#13, #32)
  -- A fresh identity, because the whole claim is that somebody with no seat anywhere
  -- can bring an event into existence and be its host without a key changing hands.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  select * into ce from public.create_event(
    'Ruth''s 40th', now() + interval '3 days', 'America/New_York', 'The garden', 'Doors 7:00 PM', 'Ruth');

  out := out || format('%s create_event mints a code off the safe alphabet (%s)',
                       case when ce.code ~ '^[A-HJ-NP-Z2-9]{6}$' then 'PASS' else 'FAIL' end, ce.code);
  out := out || format('%s the founder is host immediately, with no key changing hands',
                       case when public.is_host(ce.event_id) then 'PASS' else 'FAIL' end);

  -- An event with no folder refuses every upload, and folders_insert needs is_host --
  -- which is not true until one statement later. So it has to happen inside the RPC.
  select count(*) into n from public.events e
   where e.id = ce.event_id and e.active_folder_id is not null;
  out := out || format('%s a new event arrives with an active folder (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  select e.tier into lbl from public.events e where e.id = ce.event_id;
  out := out || format('%s a new event is house_party, not a tier nobody paid for (%s)',
                       case when lbl = 'house_party' then 'PASS' else 'FAIL' end, lbl);

  -- ==================================================================
  -- THE EVENTS THIS IDENTITY HOSTS (#17)
  -- ==================================================================
  -- `create_event` has always allowed ten per identity; nothing could list them, so a host
  -- who lost `event.current` had only the six-character code to get back in. `my_events`
  -- is the list, and it has to be a definer function because #34 revoked
  -- `hosts.auth_user_id` from every client role -- the filter cannot live in a client.
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  select count(*) into n from public.my_events() me where me.event_id = ce.event_id;
  out := out || format('%s my_events lists the event this identity just created (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  select me.role_label into lbl from public.my_events() me where me.event_id = ce.event_id;
  out := out || format('%s and carries the seat she holds there (%s)',
                       case when lbl is not null then 'PASS' else 'FAIL' end, coalesce(lbl,'null'));

  -- THE LOAD-BEARING ONE. A list that leaked other people's parties would be an IDOR
  -- wearing a convenience's clothes, and the filter is invisible from the client side.
  select count(*) into n from public.my_events() me where me.event_id = eid;
  out := out || format('%s and NOT an event this identity holds no seat at (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- #76. THE LIST IS EVERY PARTY YOU ARE IN, NOT ONLY THE ONES YOU RUN, and the seat says
  -- which. Host seats only made leaving a ONE-WAY DOOR: a guest who left to make her own
  -- event could not find the one she left, because her `guests` row is not a `hosts` row --
  -- intact, and unreachable by anything but the six-character code.
  select me.seat into lbl from public.my_events() me where me.event_id = ce.event_id;
  out := out || format('%s the seat she holds at her own event reads host (%s)',
                       case when lbl = 'host' then 'PASS' else 'FAIL' end, coalesce(lbl,'null'));
  -- #116: a HOST row names no guest. The two columns exist so a guest can walk back in as
  -- herself; on a host row they would be an invitation to open her own party as a guest.
  select count(*) into n from public.my_events() me
   where me.event_id = ce.event_id and me.guest_id is null and me.nickname is null;
  out := out || format('%s and a host row carries no guest id or nickname (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  execute 'reset role';

  -- A GUEST SEAT AT SOMEBODY ELSE'S PARTY IS IN THE LIST TOO. `eid` is the seeded event
  -- this identity holds no seat at above; joining it is what puts it there, which is the
  -- whole of #76.
  -- READ THE CODE OUTSIDE THE ROLE. Standing in `authenticated` she holds no seat at `eid`,
  -- so `events_read` correctly returns her nothing and the code comes back NULL -- which
  -- `join_event` then refuses as `unknown_code`, aborting the whole block. That is the
  -- policy working, and it is a fixture read rather than a claim about what a client sees:
  -- a real guest types the code off a place card, they do not select it.
  select e.code into gcode from public.events e where e.id = eid;

  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  myg := public.join_event(gcode, 'Ruth the guest');
  select count(*) into n from public.my_events() me where me.event_id = eid;
  out := out || format('%s a party she JOINED is in her list now (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);
  select me.seat into lbl from public.my_events() me where me.event_id = eid;
  out := out || format('%s and it reads guest, not host (%s)',
                       case when lbl = 'guest' then 'PASS' else 'FAIL' end, coalesce(lbl,'null'));
  -- NULL rather than an invented title: a guest holds no permission grade and no printed
  -- label, and a row claiming one would be `hosts` data that came from nowhere.
  select count(*) into n from public.my_events() me
   where me.event_id = eid and me.role is null and me.role_label is null;
  out := out || format('%s with no role or label invented for it (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);
  -- #116. HER OWN GUEST ID AND NAME, AND ONLY HERS. `guests` has no SELECT policy, so this
  -- row is the one way a returning guest learns who she is at a party: without it, Open
  -- landed her in a host view holding nobody's seat. `eid` is furnished with other guests,
  -- so a join that picked the wrong row would name one of them.
  select count(*) into n from public.my_events() me
   where me.event_id = eid and me.guest_id = myg and me.nickname = 'Ruth the guest';
  out := out || format('%s and it names her own guest seat and nickname (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  -- AND SHE APPEARS ONCE AT HER OWN EVENT EVEN HOLDING BOTH SEATS (#37). A founder who
  -- took a guest seat to look at her own feed holds a `hosts` row AND a `guests` row;
  -- listing her twice would show two rows with one name, one of them offering less than
  -- she has.
  perform public.join_event(ce.code, 'Ruth again');
  select count(*) into n from public.my_events() me where me.event_id = ce.event_id;
  out := out || format('%s holding BOTH seats at one event lists it once (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);
  select me.seat into lbl from public.my_events() me where me.event_id = ce.event_id;
  out := out || format('%s and the surviving row is the HOST one (%s)',
                       case when lbl = 'host' then 'PASS' else 'FAIL' end, coalesce(lbl,'null'));

  execute 'reset role';
  delete from public.guests where auth_user_id = cuid;

  -- Somebody else's session sees their own list, not hers. The same assertion from the
  -- other side, because "returns nothing extra" and "returns the right thing per caller"
  -- are different claims and only the pair rules out a function ignoring auth.uid().
  perform set_config('request.jwt.claims', json_build_object('sub',nuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  select count(*) into n from public.my_events();
  out := out || format('%s a different identity gets a different list (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);
  execute 'reset role';

  begin
    execute 'set local role anon';
    perform public.my_events();
    execute 'reset role';
    out := out || format('%s an anonymous caller can list events', 'FAIL');
  exception when others then
    execute 'reset role';
    out := out || format('%s my_events is revoked from anon (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- THE KEY EXISTS ONLY IN THE RETURN VALUE. If this ever finds a row, the plaintext is
  -- sitting in the database and every backup and support session hands over the event.
  select count(*) into n from public.host_claims hc
   where hc.host_id = ce.host_id and hc.secret_hash = upper(replace(ce.host_key,'-',''));
  out := out || format('%s only the bcrypt hash is stored, never the key itself (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- THE RECOVERY, which is the whole reason a key is minted for someone who did not need
  -- one to get in. auth.uid() is an anonymous session in a keystore on one phone, and an
  -- Android reinstall wipes it. A DIFFERENT uid presenting the key is exactly "new phone".
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',nuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  out := out || format('%s a new phone is not the host until it presents the key',
                       case when public.is_host(ce.event_id) = false then 'PASS' else 'FAIL' end);

  who := public.claim_host(ce.code, ce.host_key);
  out := out || format('%s the recovery key gets her back into her own event (%s)',
                       case when who = ce.host_id then 'PASS' else 'FAIL' end, coalesce(who::text,'null'));

  -- Typed off a note in a dim room: dashes and case are presentation, not credential.
  who := public.claim_host(lower(ce.code), lower(replace(ce.host_key,'-',' ')));
  out := out || format('%s the key survives lower case and spaces',
                       case when who = ce.host_id then 'PASS' else 'FAIL' end);

  -- ROTATION, for the note that got lost or shown to the wrong person.
  kold := ce.host_key;
  knew := public.rotate_host_key(ce.event_id);
  out := out || format('%s rotate_host_key issues a new one (%s)',
                       case when knew ~ '^[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}$'
                            then 'PASS' else 'FAIL' end, knew);
  out := out || format('%s and it is not the old one',
                       case when knew <> kold then 'PASS' else 'FAIL' end);

  -- THE HALF THAT MAKES ROTATION MEAN ANYTHING. A rotation that leaves the old key
  -- working is a rotation in name only, and it is the failure someone would discover
  -- after handing the old note to the wrong person.
  begin
    perform public.claim_host(ce.code, kold);
    out := out || format('FAIL the OLD key still opens the event after rotation');
  exception when others then
    out := out || format('%s the old key stops working once rotated (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- CREDENTIALS COME FROM A CSPRNG, and the minting function is not reachable over HTTP.
  --
  -- Both halves matter. `random()` minted these until a security review caught it, and
  -- create_event is callable by anyone who can sign in anonymously -- so an attacker
  -- could have asked for keys in a loop and read the PRNG's output stream directly,
  -- which against a pooled connection is somebody else's session state.
  --
  -- The revoke is asserted rather than assumed because this file's own GRANTS section
  -- documents the trap: `revoke ... from anon` alone is a silent no-op, since Supabase
  -- ships ALTER DEFAULT PRIVILEGES granting EXECUTE to anon and authenticated. A
  -- mint_token a client can call is an oracle on the generator behind every key here.
  begin
    perform public.mint_token(12);
    out := out || format('FAIL a client can call mint_token -- the key generator is an oracle');
  exception when others then
    out := out || format('%s mint_token is not callable by a client (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- A stranger holding neither key can do neither thing.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',guid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    perform public.rotate_host_key(ce.event_id);
    out := out || format('FAIL a stranger rotated somebody else''s host key');
  exception when others then
    out := out || format('%s only a host of that event can rotate its key (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  ------------------------------------------------ INVITING A CO-HOST (#16)
  -- SHE IS ON THE NEW PHONE NOW. The recovery assertions above rebound her seat to
  -- `nuid`, which is the whole point of them -- so `cuid` is a stranger to this event
  -- from here on, and using it would test the wrong person. The event is still
  -- house_party, which create_event made it.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',nuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  -- THE FREE TIER INCLUDES ONE HOST, and its own featureLines say so. She is that host,
  -- so there is no room -- which is a coherent ladder, not a bug, and the point of
  -- asserting it is that the cap is enforced by POSTGRES rather than by the client that
  -- would otherwise be trusted to count its own seats.
  begin
    perform public.invite_host(ce.event_id, 'DJ Marco', 'dj', 'DJ');
    out := out || format('FAIL a house_party host minted a second seat');
  exception when others then
    out := out || format('%s the free tier stops at one host (%s)',
                         case when sqlstate = '54023' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- Move to the tier whose headline is "5 hosts with roles". Service role, because
  -- `tier` is outside the column grant -- which is exactly what a purchase path would
  -- have to do, and why #30 blocks the paid tiers being reachable at all.
  execute 'reset role';
  update public.events set tier = 'event' where id = ce.event_id;
  perform set_config('request.jwt.claims', json_build_object('sub',nuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  select * into iv from public.invite_host(ce.event_id, '  DJ Marco  ', 'dj', '');
  out := out || format('%s invite_host returns a key off the safe alphabet (%s)',
                       case when iv.host_key ~ '^[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}$'
                            then 'PASS' else 'FAIL' end, iv.host_key);

  select h.role_label into lbl from public.hosts h where h.id = iv.host_id;
  out := out || format('%s an empty role_label falls back to the role name (%s)',
                       case when lbl = 'DJ' then 'PASS' else 'FAIL' end, lbl);

  -- NOBODY HOLDS THE SEAT YET. auth_user_id stays null until the key is presented, which
  -- is what makes an invitation an invitation rather than an assignment.
  --
  -- READ AS THE OWNER, because #34 revoked `auth_user_id` from `authenticated` and that
  -- includes hosts. This is a claim about the ROW, not about what a client may see -- the
  -- permission itself is asserted further down, from both a guest and a host. Leaving it
  -- under `set local role authenticated` raised 42501 and aborted the block.
  execute 'reset role';
  select count(*) into n from public.hosts h
   where h.id = iv.host_id and h.auth_user_id is null;
  out := out || format('%s the seat is unclaimed until someone presents the key (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);
  perform set_config('request.jwt.claims', json_build_object('sub',nuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  select count(*) into n from public.host_claims hc
   where hc.host_id = iv.host_id and hc.secret_hash = upper(replace(iv.host_key,'-',''));
  out := out || format('%s only the hash is stored for a co-host too (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- ONE SEAT PER PERSON. The founder holding the DJ's key must not be able to take his
  -- seat as well: it would strand the seat, and nothing on screen would say why.
  begin
    perform public.claim_host(ce.code, iv.host_key);
    out := out || format('FAIL the founder collected the co-host seat, stranding it');
  exception when others then
    out := out || format('%s one seat per person per event (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- THE DJ REDEEMS IT, with no account and a key typed off a note.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',muid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  out := out || format('%s a person holding no key is not a host',
                       case when public.is_host(ce.event_id) = false then 'PASS' else 'FAIL' end);
  who := public.claim_host(ce.code, lower(replace(iv.host_key,'-',' ')));
  out := out || format('%s the DJ redeems his key with no account (%s)',
                       case when who = iv.host_id then 'PASS' else 'FAIL' end, coalesce(who::text,'null'));
  out := out || format('%s and is a host of the event afterwards',
                       case when public.is_host(ce.event_id) then 'PASS' else 'FAIL' end);

  -- ONLY A HOST INVITES. Not a guest, not a stranger holding the event code.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',guid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    perform public.invite_host(ce.event_id, 'Gatecrasher', 'host', '');
    out := out || format('FAIL a non-host minted a seat');
  exception when others then
    out := out || format('%s only a host of that event can invite (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- THE CAPS ARE A TABLE, READABLE AND NOT WRITABLE. They are duplicated in
  -- src/domain/tiers.ts because two consumers need them and no literal crosses that
  -- boundary; src/domain/tiers.test.ts re-parses this migration and fails on drift.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',nuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  select count(*) into n from public.tier_limits;
  out := out || format('%s tier_limits is readable by a client (%s, want 4)',
                       case when n = 4 then 'PASS' else 'FAIL' end, n);
  begin
    update public.tier_limits set max_hosts = 99 where tier = 'house_party';
    out := out || format('FAIL a client rewrote the pricing caps');
  exception when others then
    out := out || format('%s nobody rewrites the caps from a client (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  ------------------------------------- CAPS AND FLAGS THE SERVER ENFORCES (#22, #21, #34)
  -- A fresh event of its own, so nothing above is entangled with what follows.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  select * into ce2 from public.create_event('Capped', now() + interval '1 day', 'UTC', 'The flat', '', 'Ruth');

  -- APPROVAL IS OFF FOR A NEW EVENT, and the tier is still the free one. Those two facts
  -- belong in one assertion: whether photos wait is the HOST'S switch on the event and not
  -- something she buys (#30, #65), so a tier creeping back into the answer is the regression
  -- worth catching. It was ON from 2026-09-20; the owner turned it OFF on 2026-10-02 (spec
  -- 003: a host mid-event has no hands free to approve). THIS ASSERTION STILL SAID ON until
  -- 2026-10-05, and passed, because no lane E run had rebuilt the database from the file
  -- since -- the local stack kept the old column default, and the schema fingerprint does
  -- not hash defaults. `supabase db reset` is what caught it.
  select e.photo_moderation, e.tier into pin, lbl
    from public.events e where e.id = ce2.event_id;
  out := out || format('%s a new event starts with approval OFF (%s, want false) on tier %s',
                       case when pin = false and lbl = 'house_party' then 'PASS' else 'FAIL' end,
                       pin, lbl);

  -- AND THE HOST CAN STILL TAKE IT OFF IN ONE WRITE, which is what makes on-by-default a
  -- default rather than a policy. `events_host_update` grants the column; a gate she
  -- could not lower would be the friction the old default existed to avoid, made
  -- permanent.
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  update public.events set photo_moderation = false where id = ce2.event_id;
  get diagnostics n = row_count;
  out := out || format('%s and the host can turn it off herself (%s rows, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);
  execute 'reset role';
  update public.events set photo_moderation = true where id = ce2.event_id;

  -- PINNING IS FREE (#70), AND THIS BLOCK USED TO ASSERT THE OPPOSITE.
  --
  -- It read: "a house_party pin is DEGRADED, not refused" -- `fold_pin_to_plan` silently set
  -- `new.pinned := false` on a tier that had not bought it. That was right for #21 and it
  -- degraded rather than refusing for a good reason, which MemoryRepository states:
  -- "Refusing to post an announcement because the plan cannot PIN it would be hostile."
  --
  -- But silent is what made it a defect on screen: the composer's Pin pill confirmed
  -- "Pinned ✓" and the notice came out unpinned, and the sent-list Pin sprang back with no
  -- toast. Two controls that lied (#70 · 2 and 3 of 5). The flag, the column and the trigger
  -- are all gone, so the assertion inverts rather than disappearing -- the interesting claim
  -- is now that a FREE event's pin STICKS.
  insert into public.broadcasts (event_id, author_host_id, author_name, author_role_label, kind, body, pinned)
  values (ce2.event_id, ce2.host_id, 'Ruth', 'Host', 'announcement', 'free tier pins', true)
  returning pinned into pin;
  out := out || format('%s a house_party pin STICKS, because pinning is free (pinned=%s, want true)',
                       case when pin = true then 'PASS' else 'FAIL' end, pin);
  select count(*) into n from public.broadcasts where event_id = ce2.event_id;
  out := out || format('%s and the announcement went out (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  -- AND NOTHING FOLDS IT ON A PAID TIER EITHER, which is the clause that stops the one above
  -- passing on a trigger that simply stopped running for `house_party` alone.
  execute 'reset role';
  update public.events set tier = 'event' where id = ce2.event_id;
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  insert into public.broadcasts (event_id, author_host_id, author_name, author_role_label, kind, body, pinned)
  values (ce2.event_id, ce2.host_id, 'Ruth', 'Host', 'announcement', 'paid tier pins', true)
  returning id, pinned into bc, pin;
  out := out || format('%s an event-tier pin sticks too (pinned=%s, want true)',
                       case when pin = true then 'PASS' else 'FAIL' end, pin);

  -- THE TRIGGER IS GONE, not merely inert. A `fold_pin_to_plan` left behind with every tier
  -- true would pass both assertions above and still be dead enforcement waiting to wake up
  -- the day somebody re-adds a column -- the #21 shape, one level down.
  select count(*) into n from pg_trigger t
    join pg_class c on c.oid = t.tgrelid
   where c.relname = 'broadcasts' and t.tgname = 'broadcasts_pin_to_plan';
  out := out || format('%s and the fold trigger is gone rather than inert (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- #26. Un-pinning. `broadcasts` carried a SELECT policy and an INSERT policy and
  -- nothing else, so a notice that stopped being true two hours in sat above the feed
  -- for the rest of the night and no control anywhere could move it.
  update public.broadcasts set pinned = false where id = bc;
  get diagnostics n = row_count;
  select b.pinned into pin from public.broadcasts b where b.id = bc;
  out := out || format('%s a host can UN-PIN (%s row, pinned=%s; want 1, false)',
                       case when n = 1 and pin = false then 'PASS' else 'FAIL' end, n, pin);

  -- ...and only `pinned`. An announcement is a thing that was SAID; a host who can edit
  -- the body of one guests have already read can rewrite history silently.
  begin
    update public.broadcasts set body = 'rewritten' where id = bc;
    out := out || format('FAIL a host rewrote the body of a sent announcement');
  exception when others then
    out := out || format('%s a host cannot rewrite a sent announcement, column grant holds (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- THIS ASSERTED THE TRAP #26 WOULD HAVE SET FOR #21, and it inverts with the feature.
  --
  -- The trap was real and the lesson outlives the code: with an INSERT-ONLY fold trigger,
  -- #26's new UPDATE policy would have left a free-tier host one statement from the pin she
  -- had just been refused -- insert it folded, then set `pinned = true` with nothing in the
  -- path to fold again. The cap undone by the feature that came after it, silently, every
  -- gate green. The trigger was `before insert OR UPDATE` for exactly that.
  --
  -- Pinning is free now (#70), so there is no cap to undo and the assertion becomes its
  -- opposite: a free-tier host pins by UPDATE too. **If a tier ever gates a column again,
  -- gate every command that can write it.**
  execute 'reset role';
  update public.events set tier = 'house_party' where id = ce2.event_id;
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  update public.broadcasts set pinned = true where id = bc;
  select b.pinned into pin from public.broadcasts b where b.id = bc;
  out := out || format('%s a free-tier host can pin by UPDATE as well as by INSERT (pinned=%s, want true)',
                       case when pin = true then 'PASS' else 'FAIL' end, pin);
  execute 'reset role';
  update public.events set tier = 'event' where id = ce2.event_id;
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  -- #34. A guest needs a host's NAME, ROLE and LABEL. auth_user_id is not theirs to see,
  -- and `toHost` dropping it client-side was never the control -- PostgREST answers
  -- whatever the grant allows.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',auid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  gcap := public.join_event(ce2.code, 'Ada');
  select h.display_name into lbl from public.hosts h where h.event_id = ce2.event_id limit 1;
  out := out || format('%s a guest still reads a host name (%s)',
                       case when lbl = 'Ruth' then 'PASS' else 'FAIL' end, coalesce(lbl,'null'));

  -- #26's other half, and the one no amount of reading the policy would settle: a guest's
  -- UPDATE returns ZERO ROWS AND RAISES NOTHING. That silent shape is exactly what
  -- `SupabaseRepository.assertWrote()` exists to catch, and the un-pin control is the
  -- newest caller of it.
  -- SHE TRIES TO UN-PIN, not to pin, and the direction is what makes the VALUE load-bearing.
  -- The row is pinned at this point (the host just pinned it), so a guest write that landed
  -- would flip it to false -- which means `pinned` still reading true proves the write did
  -- not happen, rather than merely agreeing with a literal. Asserting `pinned = false` here
  -- used to work only because nothing had ever successfully pinned it.
  update public.broadcasts set pinned = false where id = bc;
  get diagnostics n = row_count;
  select b.pinned into pin from public.broadcasts b where b.id = bc;
  out := out || format('%s a guest un-pinning affects %s rows and raises nothing, pinned=%s (want 0, true)',
                       case when n = 0 and pin = true then 'PASS' else 'FAIL' end, n, pin);
  begin
    perform h.auth_user_id from public.hosts h where h.event_id = ce2.event_id limit 1;
    out := out || format('FAIL a guest read auth_user_id off hosts');
  exception when others then
    out := out || format('%s a guest cannot read auth_user_id (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- AND NEITHER CAN A HOST, because the revoke names the ROLE `authenticated` and a host
  -- is one. That is stronger than the issue asked for, and it is deliberate: nothing on
  -- the client has ever needed the column (`SupabaseRepository.ts:526` selects named
  -- columns; `toHost` discards it), so leaving it readable to hosts would grant a
  -- capability with no caller. This assertion is here because the property SURPRISED this
  -- file -- an earlier line looked the founding host up by `where auth_user_id = huid`
  -- while standing in `authenticated`, and the 42501 aborted the whole block.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    perform h.auth_user_id from public.hosts h where h.event_id = ce2.event_id limit 1;
    out := out || format('FAIL a HOST read auth_user_id off hosts');
  exception when others then
    out := out || format('%s not even a host reads auth_user_id (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- #22. The cap join_event never had. Fill the room as service role; Ada holds one seat.
  execute 'reset role';
  update public.events set tier = 'house_party' where id = ce2.event_id;
  for i in 1..9 loop
    filler := gen_random_uuid();
    insert into auth.users (id, instance_id, aud, role, email, is_anonymous, created_at, updated_at)
    values (filler,'00000000-0000-0000-0000-000000000000','authenticated','authenticated',null,true,now(),now());
    insert into public.guests (event_id, auth_user_id, nickname) values (ce2.event_id, filler, 'Filler ' || i);
  end loop;

  perform set_config('request.jwt.claims', json_build_object('sub',buid2,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    perform public.join_event(ce2.code, 'Bo');
    out := out || format('FAIL an 11th guest joined a 10-guest event');
  exception when others then
    out := out || format('%s the 11th guest is refused with %s, which the adapter maps to event_full',
                         case when sqlstate = '54023' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- THE ONE THAT MATTERS MORE. join_event is idempotent on (event_id, auth_user_id) and
  -- that is why the session is persisted: a reinstall must land on the same row. A cap
  -- that refused a REJOIN would lock out the people already in the room.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',auid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    out := out || format('%s a guest already seated can rejoin a FULL event',
                         case when public.join_event(ce2.code, 'Ada') = gcap then 'PASS' else 'FAIL' end);
  exception when others then
    out := out || format('FAIL a rejoin at a full event was refused (%s) -- a reinstall locks them out', sqlstate);
  end;

  -- ==================================================================
  -- STAFF ARE NOT GUESTS (#37)
  -- ==================================================================
  -- The room is FULL from the block above -- 10 of 10 on house_party -- which is the only
  -- state where these mean anything. `cuid` made this event and holds ce2.host_id; she has
  -- no `guests` row, because `create_event` deliberately mints none. That gap is what made
  -- `becomeGuest` raise and left a founder with no door out of her own console.
  execute 'reset role';
  select e.guest_count into n from public.events e where e.id = ce2.event_id;
  out := out || format('%s the room is full before the host walks in (guest_count=%s, want 10)',
                       case when n = 10 then 'PASS' else 'FAIL' end, n);

  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    -- ITS CONTROL IS BO, four assertions down: the same call, the same full event, a
    -- 54023. Without that pair this would pass just as happily against a join_event that
    -- had no cap at all -- which is what a mutation of `guest_seats` alone cannot show,
    -- because the host's exemption lives in join_event's guard rather than in the count.
    hst := public.join_event(ce2.code, 'Ruth');
    out := out || format('%s a host takes a seat at her OWN full event', case when hst is not null then 'PASS' else 'FAIL' end);
  exception when others then
    out := out || format('FAIL a founder was refused a seat at her own event (%s) -- she is stranded in the console', sqlstate);
  end;

  execute 'reset role';
  select e.guest_count into n from public.events e where e.id = ce2.event_id;
  select count(*) into m from public.guests g where g.event_id = ce2.event_id;
  out := out || format('%s her seat is not a guest arriving (guest_count=%s over %s rows, want 10 over 11)',
                       case when n = 10 and m = 11 then 'PASS' else 'FAIL' end, n, m);

  -- THE ONE THAT MATTERS MOST HERE. A bypass that let the host in could just as easily
  -- have let the eleventh guest in -- `guest_seats` is subtracting a row, and if it
  -- subtracted the wrong one the cap would have quietly grown by a seat per host.
  perform set_config('request.jwt.claims', json_build_object('sub',buid2,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    perform public.join_event(ce2.code, 'Bo');
    out := out || format('FAIL an 11th guest joined after the host sat down');
  exception when others then
    out := out || format('%s the cap still refuses a stranger with the host seated (%s)',
                         case when sqlstate = '54023' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  begin
    perform public.guest_seats(ce2.event_id);
    out := out || format('FAIL guest_seats is callable by a client');
  exception when others then
    -- Not a secret, but it answers a headcount for ANY event id, and `event_preview`
    -- deliberately withholds exactly that. A revoke from `anon` alone would be a silent
    -- no-op here, which is the same trap #34 fell into.
    out := out || format('%s guest_seats is revoked from authenticated (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- A GUEST PROMOTED TO STAFF STOPS COUNTING, and a trigger on `guests` alone cannot see
  -- it: `claim_host` binds `auth_user_id` on a seat that already exists, so no row is
  -- inserted or deleted anywhere. Without `hosts_fold_guests` the stored count is simply
  -- wrong from that moment until the next arrival.
  execute 'reset role';
  insert into public.hosts (event_id, auth_user_id, display_name, role, role_label)
       values (ce2.event_id, null, 'Ada', 'dj', 'DJ') returning id into hst;
  select e.guest_count into n from public.events e where e.id = ce2.event_id;
  update public.hosts set auth_user_id = auid where id = hst;
  select e.guest_count into m from public.events e where e.id = ce2.event_id;
  out := out || format('%s binding a host seat to someone already seated drops the count (%s -> %s, want 10 -> 9)',
                       case when n = 10 and m = 9 then 'PASS' else 'FAIL' end, n, m);

  update public.hosts set auth_user_id = null where id = hst;
  select e.guest_count into n from public.events e where e.id = ce2.event_id;
  out := out || format('%s and unbinding it puts her back in the room (%s, want 10)',
                       case when n = 10 then 'PASS' else 'FAIL' end, n);

  -- Cleaned up rather than left standing: the sections below count hosts and read this
  -- event's headcount, and an extra unclaimed seat plus the founder's guest row would
  -- make those assertions describe a fixture this block invented.
  delete from public.hosts where id = hst;
  delete from public.guests where event_id = ce2.event_id and auth_user_id = cuid;

  -- ==================================================================
  -- PUSH (#27)
  -- ==================================================================
  -- ce2 is back on the `event` tier here, which is the one that carries push.
  execute 'reset role';
  update public.events set tier = 'event' where id = ce2.event_id;
  perform set_config('request.jwt.claims', json_build_object('sub',auid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  perform public.set_push_token(ce2.event_id, '  ExponentPushToken[ADA]  ');
  execute 'reset role';
  select g.push_token into lbl from public.guests g where g.id = gcap;
  out := out || format('%s set_push_token stores a trimmed token (%s)',
                       case when lbl = 'ExponentPushToken[ADA]' then 'PASS' else 'FAIL' end,
                       coalesce(lbl,'null'));

  -- THE ONE THAT MATTERS. A token is a routable address for somebody's device. `guests`
  -- has no SELECT policy and this is the assertion that keeps it that way now that the
  -- table holds something worth stealing.
  perform set_config('request.jwt.claims', json_build_object('sub',buid2,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  select count(*) into n from public.guests;
  out := out || format('%s a guest reads %s rows from guests, so no token is readable (want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- ...and cannot write over somebody else's, because the RPC scopes to auth.uid().
  perform public.set_push_token(ce2.event_id, 'ExponentPushToken[BO]');
  execute 'reset role';
  select g.push_token into lbl from public.guests g where g.id = gcap;
  out := out || format('%s another guest''s call did not overwrite it (%s)',
                       case when lbl = 'ExponentPushToken[ADA]' then 'PASS' else 'FAIL' end,
                       coalesce(lbl,'null'));

  -- A HOST HAS NO `guests` ROW, and the app calls this on open. It must be a quiet no-op
  -- or the console breaks for the founder of every event -- the same trap `loadFetchOnce`
  -- fell into with requireGuest().
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    perform public.set_push_token(ce2.event_id, 'ExponentPushToken[HOST]');
    out := out || format('PASS a host calling set_push_token is a no-op, not an error');
  exception when others then
    out := out || format('FAIL set_push_token raised for a host with no guests row (%s)', sqlstate);
  end;

  -- Clearing is the off switch, and it is the same call rather than a second one.
  perform set_config('request.jwt.claims', json_build_object('sub',auid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  perform public.set_push_token(ce2.event_id, null);
  execute 'reset role';
  select g.push_token into lbl from public.guests g where g.id = gcap;
  out := out || format('%s a null clears the token (%s)',
                       case when lbl is null then 'PASS' else 'FAIL' end, coalesce(lbl,'null'));

  -- The fan-out must NEVER cost the host her announcement. Secrets are absent here, which
  -- is the state before anyone wires credentials, and the insert must still land.
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    insert into public.broadcasts (event_id, author_host_id, author_name, author_role_label, kind, body, pinned)
    values (ce2.event_id, ce2.host_id, 'Ruth', 'Host', 'announcement', 'Push is wired', false);
    out := out || format('PASS an announcement lands even with the push secrets absent');
  exception when others then
    out := out || format('FAIL the fan-out broke the INSERT (%s)', sqlstate);
  end;

  -- Both triggers exist, and the song one is on UPDATE rather than INSERT -- a request is
  -- accepted by being updated, so an insert-side trigger would notify nobody, ever.
  execute 'reset role';
  select count(*) into n from pg_trigger
   where tgrelid = 'public.broadcasts'::regclass and tgname = 'broadcasts_fan_out_push';
  out := out || format('%s the room fan-out is on broadcasts (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);
  select count(*) into n from pg_trigger
   where tgrelid = 'public.song_requests'::regclass and tgname = 'song_requests_fan_out_push'
     and (tgtype & 16) <> 0;
  out := out || format('%s the song fan-out is on song_requests UPDATE (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  -- The tier gate lives in the table, not in a client.
  select tl.push_notifications::text into lbl from public.tier_limits tl where tl.tier = 'house_party';
  out := out || format('%s house_party does not carry push (%s)',
                       case when lbl = 'false' then 'PASS' else 'FAIL' end, lbl);
  select tl.push_notifications::text into lbl from public.tier_limits tl where tl.tier = 'event';
  out := out || format('%s the event tier does (%s)',
                       case when lbl = 'true' then 'PASS' else 'FAIL' end, lbl);

  -- Neither fan-out is callable by a client. They hold a Vault secret and address every
  -- device in the room; a reachable one is a spam cannon with a service key.
  perform set_config('request.jwt.claims', json_build_object('sub',auid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    perform public.fan_out_push();
    out := out || format('FAIL a client can call fan_out_push');
  exception when others then
    out := out || format('%s fan_out_push is not callable by a client (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;
  begin
    perform public.fan_out_song_push();
    out := out || format('FAIL a client can call fan_out_song_push');
  exception when others then
    out := out || format('%s fan_out_song_push is not callable by a client (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;
  execute 'reset role';

  -- ==================================================================
  -- SEEN BY N (#24)
  -- ==================================================================
  -- `broadcast_reads` had a policy and a fold trigger and NO WRITER for the whole life of
  -- this schema, so `seen_count` summed an empty table and every announcement read
  -- "seen by 0" forever. `chat.markRead()` writes it now, and these are the two halves no
  -- client-side test can see: that the policy admits a guest's OWN read and refuses one
  -- forged for somebody else, and that the fold does not count staff.
  execute 'reset role';
  insert into public.broadcasts (event_id, author_host_id, author_name, author_role_label, kind, body)
       values (ce2.event_id, ce2.host_id, 'Ruth', 'Host', 'announcement', 'seen-by fixture')
    returning id into bc;

  perform set_config('request.jwt.claims', json_build_object('sub',auid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  insert into public.broadcast_reads (broadcast_id, guest_id) values (bc, gcap);
  execute 'reset role';
  select b.seen_count into n from public.broadcasts b where b.id = bc;
  out := out || format('%s a guest reading an announcement moves seen_count (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  -- FORGING SOMEBODY ELSE'S READ. `reads_own` checks the row's guest_id against
  -- my_guest_id() for that broadcast's event, so this is a WITH CHECK violation and
  -- raises -- unlike a refused UPDATE, which returns zero rows and says nothing.
  perform set_config('request.jwt.claims', json_build_object('sub',buid2,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    insert into public.broadcast_reads (broadcast_id, guest_id) values (bc, gcap);
    out := out || format('FAIL a guest marked an announcement read AS SOMEBODY ELSE');
  exception when others then
    out := out || format('%s a read cannot be filed under another guest (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- STAFF ARE NOT READERS, which is `guest_seats` one level down. The host takes a seat at
  -- her own event -- the thing #37 makes possible -- and reads her own announcement. The
  -- row is stored; it is simply not counted, because "seen by 1" the moment its author
  -- looks at it is the same lie as a brand-new party reading "1 already here".
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  hst := public.join_event(ce2.code, 'Ruth');
  insert into public.broadcast_reads (broadcast_id, guest_id) values (bc, hst);
  execute 'reset role';
  select b.seen_count into n from public.broadcasts b where b.id = bc;
  select count(*) into m from public.broadcast_reads r where r.broadcast_id = bc;
  out := out || format('%s the host reading her own announcement is stored and not counted (seen_count=%s over %s rows, want 1 over 2)',
                       case when n = 1 and m = 2 then 'PASS' else 'FAIL' end, n, m);

  -- ...and the fold is a recount, not an increment, so removing a read puts it back.
  delete from public.broadcast_reads where broadcast_id = bc and guest_id = gcap;
  select b.seen_count into n from public.broadcasts b where b.id = bc;
  out := out || format('%s and taking a read away recounts rather than decrements (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  delete from public.guests where event_id = ce2.event_id and auth_user_id = cuid;

  -- ==================================================================
  -- YOUR OWN NAME (#43), AND THE POLICY THAT COULD NEVER FIRE (#36)
  -- ==================================================================
  -- `guests_update_self` claimed a guest could update their own row and never could:
  -- `guests` has no SELECT policy, so the read behind `UPDATE ... WHERE` matches nothing,
  -- and PostgREST always sends a WHERE. It is deleted rather than left as documentation
  -- for an implementation that fails SILENTLY -- the shape `assertWrote()` exists for.
  --
  -- Note the format() on every line below, including the ones with no substitution.
  -- `text[] || 'a bare literal'` parses the literal as an ARRAY LITERAL and raises 22P02
  -- inside whatever exception handler you are standing in -- which, here, reported a
  -- perfectly good function as uncallable. It has cost this file twice now.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',auid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  insert into public.song_requests (event_id, title, artist, requested_by_guest_id, requested_by_name)
       values (ce2.event_id, 'Blue Monday', 'New Order', gcap, 'Ada') returning id into bc;

  lbl := public.set_nickname(ce2.event_id, '  Wren  ');
  out := out || format('%s set_nickname returns the STORED name, trimmed (%s, want Wren)',
                       case when lbl = 'Wren' then 'PASS' else 'FAIL' end, lbl);

  execute 'reset role';
  select g.nickname into lbl from public.guests g where g.id = gcap;
  out := out || format('%s the guests row is renamed (%s)',
                       case when lbl = 'Wren' then 'PASS' else 'FAIL' end, coalesce(lbl,'null'));

  -- THE HALF THAT MAKES IT A RENAME. `requested_by_name` is denormalised and `not null` so
  -- a deleted guest does not blank the history; a rename that moved only `guests.nickname`
  -- leaves the old name in front of the room, which is the state it was opened to fix.
  select r.requested_by_name into lbl from public.song_requests r where r.id = bc;
  out := out || format('%s and so is the copy on a request already sent (%s)',
                       case when lbl = 'Wren' then 'PASS' else 'FAIL' end, coalesce(lbl,'null'));

  perform set_config('request.jwt.claims', json_build_object('sub',auid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  lbl := public.set_nickname(ce2.event_id, repeat('W', 60));
  out := out || format('%s a 60-character name is capped at 40 (%s)',
                       case when length(lbl) = 40 then 'PASS' else 'FAIL' end, length(lbl));

  begin
    perform public.set_nickname(ce2.event_id, '   ');
    out := out || format('%s an empty nickname was stored', 'FAIL');
  exception when others then
    out := out || format('%s an empty nickname is refused (%s)',
                         case when sqlstate = '22023' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- A stranger to this event. `my_guest_id` is null for them, so there is no row to name.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',nuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    perform public.set_nickname(ce2.event_id, 'Interloper');
    out := out || format('%s a non-member renamed somebody in an event they are not in', 'FAIL');
  exception when others then
    out := out || format('%s a non-member cannot rename anyone here (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- #36 ITSELF, and the reason the function exists at all.
  perform set_config('request.jwt.claims', json_build_object('sub',auid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  update public.guests set nickname = 'Direct' where auth_user_id = auid;
  get diagnostics n = row_count;
  execute 'reset role';
  select g.nickname into lbl from public.guests g where g.id = gcap;
  out := out || format('%s a direct UPDATE touches %s rows and changes nothing',
                       case when n = 0 and lbl <> 'Direct' then 'PASS' else 'FAIL' end, n);

  select count(*) into n from pg_policies
   where schemaname = 'public' and tablename = 'guests' and policyname = 'guests_update_self';
  out := out || format('%s guests_update_self is gone rather than left as documentation (%s)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- Restore the name the sections after this one read back.
  execute 'reset role';
  update public.guests set nickname = 'Ada' where id = gcap;
  delete from public.song_requests where id = bc;

  -- ==================================================================
  -- ONE SONG, ONE ROW (#44)
  -- ==================================================================
  -- `music.request` inserted unconditionally, and the queue is ranked by votes -- so two
  -- people asking for the same song produced two rows with one vote each, and the
  -- most-wanted song of the night could sit under songs one person asked for. The unique
  -- index is what decides two requests are the same song, which is the only place a second
  -- client cannot disagree with.
  -- SEAT buid2 FIRST, and this is the bug that kept the whole file from ever running past
  -- here. `buid2` is the guest the CAP REFUSED a few hundred lines above -- that refusal is
  -- the point of the 54023 assertion -- so she holds no seat, and `request_song` correctly
  -- raises "not a guest of this event". Every assertion below this line had therefore never
  -- executed. Seated DIRECTLY rather than through `join_event`, the same way the cap fillers
  -- are, because the event is at its cap by construction and this section is about song
  -- merging rather than about joining.
  execute 'reset role';
  insert into public.guests (event_id, auth_user_id, nickname)
       values (ce2.event_id, buid2, 'Bo')
  on conflict do nothing;

  perform set_config('request.jwt.claims', json_build_object('sub',auid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  select r.request_id into g1 from public.request_song(ce2.event_id, 'Dancing Queen', 'ABBA') r;

  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',buid2,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  -- Typed the way somebody else types it.
  select r.request_id, r.merged into g2, pin from public.request_song(ce2.event_id, '  dancing  queen! ', 'abba') r;

  execute 'reset role';
  out := out || format('%s two spellings resolve to ONE row',
                       case when g1 = g2 then 'PASS' else 'FAIL' end);
  out := out || format('%s and the caller is TOLD it merged, so the screen can say so',
                       case when pin then 'PASS' else 'FAIL' end);

  select count(*) into n from public.song_requests where event_id = ce2.event_id;
  select vote_count into m from public.song_requests where id = g1;
  out := out || format('%s one row carrying both votes (%s row(s), %s votes -- want 1 and 2)',
                       case when n = 1 and m = 2 then 'PASS' else 'FAIL' end, n, m);

  -- Asking again for something you already voted for is the desired state arriving twice.
  perform set_config('request.jwt.claims', json_build_object('sub',buid2,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  perform public.request_song(ce2.event_id, 'DANCING QUEEN', 'ABBA');
  execute 'reset role';
  select vote_count into m from public.song_requests where id = g1;
  out := out || format('%s asking twice does not vote twice (%s, want 2)',
                       case when m = 2 then 'PASS' else 'FAIL' end, m);

  -- THE PARTIAL INDEX. A song that has been played can come round again; unique forever
  -- would make that impossible, quietly, hours after the row that caused it.
  update public.song_requests set status = 'played' where id = g1;
  perform set_config('request.jwt.claims', json_build_object('sub',auid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  select r.request_id into g2 from public.request_song(ce2.event_id, 'Dancing Queen', 'ABBA') r;
  execute 'reset role';
  out := out || format('%s a played song can be requested again',
                       case when g2 <> g1 then 'PASS' else 'FAIL' end);

  -- The same title by a different artist is a different song: the key is both fields.
  perform set_config('request.jwt.claims', json_build_object('sub',auid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  select r.request_id into g1 from public.request_song(ce2.event_id, 'Alive', 'Pearl Jam') r;
  select r.request_id into g2 from public.request_song(ce2.event_id, 'Alive', 'Sia') r;
  out := out || format('%s the same title by another artist is another song',
                       case when g1 <> g2 then 'PASS' else 'FAIL' end);

  begin
    perform public.request_song(ce2.event_id, '   ', 'ABBA');
    out := out || format('%s an empty title was stored', 'FAIL');
  exception when others then
    out := out || format('%s an empty title is refused (%s)',
                         case when sqlstate = '22023' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- A stranger to this event. `my_guest_id` is null for them, so there is nothing to
  -- attribute a request to -- which is what `requests_insert` enforced before this
  -- function existed, and why the function takes the guest id from the session rather
  -- than from its caller.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',nuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    perform public.request_song(ce2.event_id, 'Anything', '');
    out := out || format('%s a non-member requested a song', 'FAIL');
  exception when others then
    out := out || format('%s a non-member cannot request a song (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;
  execute 'reset role';
  delete from public.song_requests where event_id = ce2.event_id;

  -- ==================================================================
  -- RETENTION (#40)
  -- ==================================================================
  -- The album has promised "kept for N days after the event" since #23. These assert the
  -- half that decides WHAT expires; the deleting is an Edge Function, because
  -- `storage.protect_delete()` refuses every direct delete on storage.objects -- which the
  -- storage block above already proves.
  execute 'reset role';
  insert into public.photos (id, event_id, folder_id, uploaded_by_guest_id, uploaded_by_name,
                             status, hue, storage_path, thumb_path)
  select gen_random_uuid(), ce2.event_id, e.active_folder_id, gcap, 'Ada', 'approved', 200,
         ce2.event_id || '/ret.jpg', ce2.event_id || '/ret_t.jpg'
    from public.events e where e.id = ce2.event_id
  returning id into spho;

  -- #90: a pulled-back date alone expires NOTHING -- the clock is floored at created_at, so a
  -- co-host cannot move starts_at 400 days back and hand the album to the 04:17 sweep.
  update public.events set tier = 'house_party', starts_at = now() - interval '400 days'
   where id = ce2.event_id;
  select count(*) into n from public.photos_past_retention(500) where id = spho;
  out := out || format('%s a starts_at pulled back before the event was made expires nothing (#90) (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- A GENUINELY OLD event (made long ago too) does expire.
  update public.events set created_at = now() - interval '400 days' where id = ce2.event_id;
  select count(*) into n from public.photos_past_retention(500) where id = spho;
  out := out || format('%s an expired free-tier photo is selected (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  -- THE CLOCK RUNS FROM `starts_at`, which is what the album already says out loud: "kept
  -- for N days after THE EVENT". Building it from the photo's own created_at would let a
  -- late upload outlive the party and quietly break a promise already on screen.
  update public.events set starts_at = now() where id = ce2.event_id;
  select count(*) into n from public.photos_past_retention(500) where id = spho;
  out := out || format('%s and not while the event is recent -- the clock is starts_at (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- NULL IS NEVER. `0` would mean the opposite and read as plausible, which is why the
  -- column is nullable rather than defaulted.
  update public.events set tier = 'venue', starts_at = now() - interval '4000 days'
   where id = ce2.event_id;
  select count(*) into n from public.photos_past_retention(500) where id = spho;
  out := out || format('%s an unlimited tier is never swept, however old (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- NONE OF THE THREE IS A CLIENT'S BUSINESS. One lists what is about to be destroyed
  -- across every event in the project; one is an oracle on the sweep's credential; one
  -- fires the sweep itself.
  perform set_config('request.jwt.claims', json_build_object('sub',auid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    perform public.photos_past_retention(1);
    out := out || format('%s a guest listed what is about to be deleted', 'FAIL');
  exception when others then
    out := out || format('%s photos_past_retention is revoked from clients (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;
  begin
    perform public.sweep_authorised('guess');
    out := out || format('%s a client can test sweep keys', 'FAIL');
  exception when others then
    out := out || format('%s sweep_authorised is revoked from clients (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;
  begin
    perform public.run_photo_sweep();
    out := out || format('%s a client can fire the sweep', 'FAIL');
  exception when others then
    out := out || format('%s run_photo_sweep is revoked from clients (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  execute 'reset role';
  out := out || format('%s a wrong sweep key is refused',
                       case when public.sweep_authorised('nope') = false then 'PASS' else 'FAIL' end);

  -- #51: the same guard on the push fan-out. `send-push` reads every guest's push token
  -- with the service role and posts to Expo, and the functions gateway only proves the
  -- caller holds a project JWT -- and the anon key is public. Without this the endpoint is
  -- a notification blaster for anyone holding the app's own key.
  begin
    execute 'set local role authenticated';
    perform public.push_authorised('nope');
    execute 'reset role';
    out := out || format('%s a client can ask whether a push key is right', 'FAIL');
  exception when others then
    execute 'reset role';
    out := out || format('%s push_authorised is revoked from clients (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  out := out || format('%s a wrong push key is refused',
                       case when public.push_authorised('nope') = false then 'PASS' else 'FAIL' end);
  -- Not armed and wrong answer identically, so a prober cannot learn whether push is live.
  out := out || format('%s and so is a null one',
                       case when public.push_authorised(null) = false then 'PASS' else 'FAIL' end);
  -- ==================================================================
  -- AN EVENT THAT HAS ENDED (#41)
  -- ==================================================================
  -- `tier_limits.event_ttl_hours` had NO READER anywhere -- one grep hit outside
  -- `src/domain/tiers.ts` and it was a comment in a seed file -- so a free event opened on
  -- Friday still took chat, songs and photos the following Wednesday. `event_is_open()`
  -- reads it now and the write policies consult it.
  --
  -- ONLY THIS LANE CAN SEE THE ENFORCEMENT. `MemoryRepository` mirrors the window in
  -- TypeScript so the harness is not kinder than the backend, but a mirror is not a gate:
  -- whether POSTGRES refuses is a question no other check here can ask.
  --
  -- `ce2` is moved back eleven days and dropped to `house_party`, whose window is 168 hours.
  execute 'reset role';
  -- A SUBJECT TO REPORT, CREATED WHILE THE EVENT IS STILL OPEN and owned by somebody other
  -- than Ada, because `file_report` refuses a self-report. Without this the reporting
  -- assertion below had nothing real to aim at and passed on a 42501 that meant "no such
  -- subject" -- an assertion measuring the wrong thing, which is the one failure mode this
  -- file exists to avoid.
  select g.id into ttlpho from public.guests g
   where g.event_id = ce2.event_id and g.id <> gcap limit 1;
  insert into public.song_requests (event_id, title, artist, requested_by_guest_id, requested_by_name)
  values (ce2.event_id, 'Disco 2000', 'Pulp', ttlpho, 'Filler 1')
  returning id into ttlreq;

  -- ...and a run-of-show row, so the DELETE assertion further down has something real to
  -- remove rather than reporting 0 for the wrong reason.
  insert into public.schedule_items (event_id, position, time_label, title, place)
  values (ce2.event_id, 1, '9:00 PM', 'Speeches', 'Barn') returning id into sch1;

  update public.events
     set tier = 'house_party', starts_at = now() - interval '11 days'
   where id = ce2.event_id;

  out := out || format('%s a free event 11 days past its start is closed (%s, want false)',
                       case when public.event_is_open(ce2.event_id) = false then 'PASS' else 'FAIL' end,
                       public.event_is_open(ce2.event_id));

  -- THE PAID TIERS HAVE NO WINDOW AT ALL, and this is what stops the assertion above
  -- passing on a function that simply returns false for everything.
  update public.events set tier = 'event' where id = ce2.event_id;
  out := out || format('%s the same event on a paid tier is open (%s, want true)',
                       case when public.event_is_open(ce2.event_id) = true then 'PASS' else 'FAIL' end,
                       public.event_is_open(ce2.event_id));
  update public.events set tier = 'house_party' where id = ce2.event_id;

  ------------------------------------------------------------- WRITES ARE REFUSED
  perform set_config('request.jwt.claims', json_build_object('sub',auid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  -- A PHOTO. `photos_insert`'s `with check` carries the window, so this is a policy
  -- refusal: 42501, raised, not silent -- an INSERT that fails a `with check` throws where
  -- an UPDATE that matches no row does not.
  begin
    insert into public.photos (event_id, folder_id, uploaded_by_guest_id, uploaded_by_name, hue)
    values (ce2.event_id, fid, gcap, 'Ada', 10);
    out := out || format('FAIL a guest uploaded a photo to an event that has ended');
  exception when others then
    out := out || format('%s a photo is refused on a closed event (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- A SONG REQUEST, AND THIS IS THE ONE THE POLICY CANNOT CATCH. `request_song` is SECURITY
  -- DEFINER, so it bypasses row-level security entirely and `requests_insert`'s window
  -- clause never runs on this path -- which is the path `music.request` actually uses (#44).
  -- The check had to go INSIDE the function; without it every song request would have
  -- landed on an expired event while the policy gate read green.
  begin
    perform public.request_song(ce2.event_id, 'Common People', 'Pulp');
    out := out || format('FAIL a song was requested on an event that has ended');
  exception when others then
    out := out || format('%s request_song refuses a closed event, bypassing RLS as it does (%s)',
                         case when sqlstate = '22023' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  ------------------------------------------------------------- READS DO NOT STOP
  -- THE HALF MOST LIKELY TO BE GOT WRONG, and the reason the window lives in `with check`
  -- rather than `using`. An expiry that blanked the screen would be a worse product than no
  -- expiry: the album is still there to save until #40's retention clock runs out.
  select count(*) into n from public.broadcasts where event_id = ce2.event_id;
  out := out || format('%s a guest still READS the feed of a closed event (%s rows)',
                       case when n >= 1 then 'PASS' else 'FAIL' end, n);
  select count(*) into n from public.photos where event_id = ce2.event_id;
  out := out || format('%s and still reads its photos (%s rows)',
                       case when n >= 1 then 'PASS' else 'FAIL' end, n);

  -- AND SAFETY DOES NOT STOP EITHER. The album stays visible for another three weeks, so
  -- somebody has to be able to report what they can still see. That obligation does not
  -- expire because a party did -- the same call #65 made when it ungated `hide`.
  begin
    perform public.file_report(ce2.event_id, 'song_request', ttlreq, 'other', '');
    out := out || format('PASS reporting a song still works on a closed event');
  exception when others then
    -- ANY error is a failure here, not just a 22023. The first draft accepted anything that
    -- was not the closed-event errcode, and passed on a 42501 raised because the subject did
    -- not exist -- green while measuring nothing, over the one assertion in this block that
    -- is about somebody's safety.
    out := out || format('FAIL reporting was refused on a closed event (%s)', sqlstate);
  end;

  ------------------------------------------------ AND A HOST IS REFUSED THE SAME WAY
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    insert into public.broadcasts (event_id, author_host_id, author_name, author_role_label, kind, body)
    values (ce2.event_id, ce2.host_id, 'Ruth', 'Host', 'announcement', 'anyone still here?');
    out := out || format('FAIL a host announced to an event that has ended');
  exception when others then
    out := out || format('%s a host cannot announce to a closed event either (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- AND SHE CAN STILL DELETE, WHICH IS WHAT PINS `with check` OVER `using`. `schedule_write`
  -- is `for all`; a DELETE consults only `using`, so putting the window there instead would
  -- also stop a host tidying a run-of-show row after the event -- punishing housekeeping to
  -- enforce a paywall. This is the assertion that fails if somebody "simplifies" the two
  -- clauses into one.
  delete from public.schedule_items where id = sch1;
  get diagnostics n = row_count;
  out := out || format('%s a host can still DELETE from a closed event (%s row, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  -- BUT SHE CAN STILL CHANGE THE TIER, WHICH IS HOW PAYING REOPENS IT. If
  -- `events_host_update` carried the window the event would be sealed shut forever and the
  -- paywall would have no door -- enforcing a boundary by making it unliftable.
  update public.events set venue = 'The Anchor' where id = ce2.event_id;
  get diagnostics n = row_count;
  out := out || format('%s a host can still edit a closed event, so upgrading can reopen it (%s row)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  execute 'reset role';
  update public.events
     set tier = 'event', starts_at = now() + interval '1 day'
   where id = ce2.event_id;

  -- ==================================================================
  -- NOTHING A HOST SENDS IS PERMANENT (#68)
  -- ==================================================================
  -- `broadcasts` carried SELECT, INSERT and a `pinned`-scoped UPDATE and NO DELETE policy,
  -- so an announcement with the wrong address in it was on every phone in the room
  -- permanently -- and `fan_out_push` had already delivered it.
  --
  -- ONLY THIS LANE CAN SEE ANY OF IT. Lane B boots `MemoryRepository`, where the feed is an
  -- array and a filter always works; the unit tests drive `FakeClient`, which records what
  -- was sent and never evaluates a policy. Whether Postgres ADMITS a host and REFUSES a
  -- guest is a question no other check here can ask.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  insert into public.broadcasts (event_id, author_host_id, author_name, author_role_label, kind, body)
  values (ce2.event_id, ce2.host_id, 'Ruth', 'Host', 'announcement', 'Wrong address, sorry.')
  returning id into bdel;

  -- THE GUEST FIRST, because she must fail against a row that still exists. Running the
  -- host's delete first would leave her deleting nothing, and `0 rows` would then be the
  -- right answer for the wrong reason -- the shape that made an earlier assertion in this
  -- file pass only because nothing had ever successfully pinned.
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',auid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  delete from public.broadcasts where id = bdel;
  get diagnostics n = row_count;
  out := out || format('%s a guest DELETE on broadcasts affects %s rows and raises nothing (want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);
  -- AND THE ROW IS STILL THERE. `row_count = 0` alone is also what a successful delete of
  -- an already-missing row reports, so the survival is the half that makes it a refusal.
  select count(*) into n from public.broadcasts where id = bdel;
  out := out || format('%s and the announcement survives her (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  delete from public.broadcasts where id = bdel;
  get diagnostics n = row_count;
  out := out || format('%s a host DELETE on broadcasts affects %s rows (want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);
  select count(*) into n from public.broadcasts where id = bdel;
  out := out || format('%s and it is gone from the room (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- THE EVENT ITSELF IS STILL UNDELETABLE, and nothing guarded that but a policy's absence
  -- -- exactly the state `folders` was in before the block above. One `events` row cascades
  -- through sixteen tables: every photo byte is stranded permanently (`hosts` cascades too,
  -- so `is_host()` goes false and `event_photos_delete` can never admit anyone for that
  -- prefix again) and `reports` cascades, erasing the moderation record the person
  -- complained about would most like erased. Deletion has to be bytes-first through the
  -- Storage API with a service role; until that exists, this is the guard.
  delete from public.events where id = ce2.event_id;
  get diagnostics n = row_count;
  out := out || format('%s a host DELETE on events affects %s rows (want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- THE RUN-OF-SHOW CURSOR, AND THREE COMMENTS IN THE CLIENT SAID THIS ALREADY WORKED.
  -- `events.now_schedule_item_id` was a bare `uuid` with no foreign key, while
  -- `repository.ts`, `SupabaseRepository.schedule.remove` and `MemoryRepository.schedule.remove`
  -- each stated the cursor is cleared by "the column's own `on delete set null`". The memory
  -- adapter SIMULATES it, so every journey rendered behaviour the database did not have.
  insert into public.schedule_items (event_id, position, time_label, title, place)
  values (ce2.event_id, 1, '8:00 PM', 'Speeches', 'Barn') returning id into sch1;
  insert into public.schedule_items (event_id, position, time_label, title, place)
  values (ce2.event_id, 2, '9:00 PM', 'Cake', 'Barn') returning id into sch2;

  perform public.start_schedule_item(sch1);
  select e.now_schedule_item_id into cur from public.events e where e.id = ce2.event_id;
  out := out || format('%s starting a row moves the cursor onto it (%s)',
                       case when cur = sch1 then 'PASS' else 'FAIL' end, coalesce(cur::text,'null'));

  delete from public.schedule_items where id = sch1;
  select e.now_schedule_item_id into cur from public.events e where e.id = ce2.event_id;
  out := out || format('%s deleting the RUNNING row nulls the cursor (%s, want null)',
                       case when cur is null then 'PASS' else 'FAIL' end, coalesce(cur::text,'null'));

  -- THE GUARD IS STILL ARMED AFTER A DELETE, which is a weaker claim than the one this
  -- comment first made and is the one that is true. The first version said a dangling
  -- pointer DISARMED the rewind guard; dropping the constraint on a local stack and
  -- re-running showed this assertion still passing, because a dangling cursor and a NULL
  -- cursor both yield a null `v_cur_pos` and the guard is inert either way. The constraint
  -- earns its place on the adapter divergence instead -- see the migration's own note.
  --
  -- So what this asserts is narrower and still worth having: after deleting the running row
  -- and starting another, a step backwards is refused. It fails if the guard is removed.
  perform public.start_schedule_item(sch2);
  insert into public.schedule_items (event_id, position, time_label, title, place)
  values (ce2.event_id, 0, '7:00 PM', 'Doors', 'Barn') returning id into sch1;
  begin
    perform public.start_schedule_item(sch1);
    out := out || format('FAIL the rewind guard let the cursor walk backwards');
  exception when others then
    out := out || format('%s and the rewind guard still refuses a step backwards (%s)',
                         case when sqlstate = 'P0001' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- Deleting a row that is NOT the cursor leaves the cursor alone, which is the other half
  -- of `set null` -- a constraint that nulled on any sibling delete would pass the assertion
  -- above and stop the evening every time a host tidied the list.
  delete from public.schedule_items where id = sch1;
  select e.now_schedule_item_id into cur from public.events e where e.id = ce2.event_id;
  out := out || format('%s deleting a DIFFERENT row leaves the cursor where it was (%s)',
                       case when cur = sch2 then 'PASS' else 'FAIL' end, coalesce(cur::text,'null'));

  execute 'reset role';
  delete from public.schedule_items where event_id = ce2.event_id;

  delete from public.photos where id = spho;
  update public.events set tier = 'event', starts_at = now() + interval '1 day' where id = ce2.event_id;

  ------------------------------------------------ WHAT DELETING AN ACCOUNT WOULD COST (#19)
  -- Apple 5.1.1(v) makes in-app deletion mandatory the day sign-in ships, and #18 shipped
  -- it. The confirmation has to READ THE COUNTS FIRST, because what it destroys is not only
  -- hers: `photos` cascades from `events`, and those are her guests' photographs of
  -- identifiable people. A sheet saying "this cannot be undone" over a number nobody
  -- counted is not consent.
  --
  -- NOTHING HERE DELETES ANYTHING, which is the design: `storage.protect_delete()` refuses
  -- every direct SQL delete on `storage.objects` (asserted above), so the bytes can only go
  -- through the Storage API with a service role. These two functions answer the questions;
  -- `supabase/functions/delete-account` does the work.
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  select * into imp from public.my_deletion_impact();
  -- SHE HOLDS EXACTLY ONE SEAT BY NOW, AND THE FIRST DRAFT OF THIS SAID TWO. `ce` was
  -- hers, and the `claim_host` block above REBOUND its founding seat to `nuid` and put
  -- `muid` on it as a DJ -- so `ce` is not hers to delete and `ce2` is the only event she
  -- is alone at. The expectation was arithmetic over an assumed fixture, which is the same
  -- mistake `EXPECTED_ASSERTIONS` made when it was 143 over a lane that had never run. The
  -- state was MEASURED and the number follows it.
  out := out || format('%s deletion impact counts the events she holds alone (%s, want 1)',
                       case when imp.events_deleted = 1 then 'PASS' else 'FAIL' end,
                       imp.events_deleted);
  out := out || format('%s and keeps none, because the seat she lost is not hers to keep (%s, want 0)',
                       case when imp.events_kept = 0 then 'PASS' else 'FAIL' end,
                       imp.events_kept);

  -- AND IT NAMES THE RIGHT EVENT, not merely the right NUMBER of them. A function that
  -- counted correctly while naming the wrong rows would pass every count above and then
  -- delete somebody else's party. Read with the role reset because `sole_host_events` is
  -- revoked from every client role -- which is the assertion two blocks down.
  execute 'reset role';
  select count(*) into n from public.sole_host_events(cuid) e where e = ce2.event_id;
  out := out || format('%s and the dying set NAMES ce2 (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);
  -- The other half: `ce` is hers no longer, and a set built from "events she founded"
  -- rather than "seats she holds" would still be carrying it.
  select count(*) into n from public.sole_host_events(cuid) e where e = ce.event_id;
  out := out || format('%s and does NOT name the event whose seat she lost (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  -- THE CLAUSE THE WHOLE FEATURE TURNS ON. Invite a DJ to ce2 and it stops being hers to
  -- destroy: an event with anybody else's seat on it SURVIVES, and only her own seat goes.
  -- Without this a host deleting her account would take a staffed party, two other people's
  -- work and every guest's photographs with her.
  select * into iv from public.invite_host(ce2.event_id, 'Deletion DJ', 'dj', 'DJ');
  select * into imp from public.my_deletion_impact();
  out := out || format('%s a seat somebody else holds moves that event OUT of the deletion (%s, want 0)',
                       case when imp.events_deleted = 0 then 'PASS' else 'FAIL' end,
                       imp.events_deleted);
  out := out || format('%s and into the kept column instead (%s, want 1)',
                       case when imp.events_kept = 1 then 'PASS' else 'FAIL' end,
                       imp.events_kept);

  execute 'reset role';

  -- AN UNCLAIMED SEAT STILL COUNTS, and that is deliberate rather than an oversight.
  -- `invite_host` mints a seat with `auth_user_id` NULL -- the DJ has a printed key and no
  -- account. Reading "no other seat" as "no other ACCOUNT" would delete the event out from
  -- under a person who has the key in their pocket and has simply not arrived yet.
  --
  -- READ WITH THE ROLE RESET, and that is not a convenience. #34 revoked
  -- `hosts.auth_user_id` from every client role, so this same SELECT standing in
  -- `authenticated` raises 42501 outside any handler and ABORTS THE WHOLE BLOCK -- which is
  -- exactly how two assertions killed this lane once before, and how the nameless photo
  -- insert killed it the time before that. It is a claim about the FIXTURE, not about what
  -- a client may see, so it belongs outside the role.
  select count(*) into n from public.hosts h
   where h.event_id = ce2.event_id and h.auth_user_id is null;
  out := out || format('%s and it counts even though that seat has no account yet (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  -- A STRANGER'S IMPACT IS ZERO, which is the same shape as `my_events` not leaking other
  -- people's parties. A function that ignored auth.uid() would report HER estate to him.
  perform set_config('request.jwt.claims', json_build_object('sub',nuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  select * into imp from public.my_deletion_impact();
  -- HIS OWN ESTATE, NOT HERS, and the interesting half is that it is not zero either. He
  -- holds `ce`, which also carries `muid`'s DJ seat -- so it is KEPT for him and dies with
  -- nobody. A pair of zeros here would have been satisfied by a function that returns
  -- nothing to everyone; this is satisfied only by one that answers per caller.
  out := out || format('%s somebody else gets HIS estate: kept %s (want 1), deleted %s (want 0)',
                       case when imp.events_kept = 1 and imp.events_deleted = 0 then 'PASS' else 'FAIL' end,
                       imp.events_kept, imp.events_deleted);
  execute 'reset role';

  -- AND ce2 HAS LEFT THE DYING SET BY NAME, which is the pair to the assertion above: it
  -- was named there and must not be named here. Together they rule out a function that
  -- simply returns nothing, which every count-based assertion on its own would accept.
  select count(*) into n from public.sole_host_events(cuid) e where e = ce2.event_id;
  out := out || format('%s and ce2 has left the dying set by name (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  ------------------------------------------- DELETING ONE EVENT AND KEEPING YOUR ACCOUNT (#73)
  -- `create_event` allows ten events per identity FOREVER, so a host who made three to try
  -- the app has burned three of her ten and #19 gave her only the nuclear option. Who may
  -- delete ONE is the question this block pins, and the answer is not "a host".
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  -- THE FOUNDER IS THE FIRST SEAT, not the permission grade. `create_event` inserts it;
  -- `invite_host` can mint another at `role = 'host'` -- which is exactly why grade cannot
  -- be the test.
  select public.is_event_founder(ce2.event_id) into pin;
  out := out || format('%s the founder is recognised at her own event (%s, want true)',
                       case when pin then 'PASS' else 'FAIL' end, pin);

  select public.event_deletion_impact(ce2.event_id) is not null into pin;
  select count(*) into n from public.event_deletion_impact(ce2.event_id) i where i.co_hosts = 1;
  -- The DJ invited above still holds a seat there, and she is what makes this sentence
  -- different from the account one: account deletion KEEPS an event somebody else sits at,
  -- this takes it, so the confirmation has to say how many people lose it.
  out := out || format('%s and the impact counts the co-host who would lose their seat (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  execute 'reset role';

  -- A CO-HOST AT `role = 'host'` IS NOT THE FOUNDER, and this assertion had to be written
  -- twice. The first version bound the DJ seat above -- `role = 'dj'` -- so a founder test
  -- that merely read the GRADE gave the same answer and the mutation SURVIVED. The whole
  -- claim is about somebody holding host grade who did not create the party, so the fixture
  -- has to mint one.
  select * into iv from public.invite_host(ce2.event_id, 'Second host', 'host', 'Co-host');
  update public.hosts set auth_user_id = nuid where id = iv.host_id;
  perform set_config('request.jwt.claims', json_build_object('sub',nuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  select public.is_event_founder(ce2.event_id) into pin;
  out := out || format('%s a co-host holding a seat there is NOT the founder (%s, want false)',
                       case when pin = false then 'PASS' else 'FAIL' end, pin);
  -- AND HER IMPACT READS ZERO rather than raising: the sheet is never drawn for her, and a
  -- read that can fail is worse than one that answers honestly about nothing.
  select count(*) into n from public.event_deletion_impact(ce2.event_id) i
   where i.photos = 0 and i.guests = 0 and i.co_hosts = 0;
  out := out || format('%s and reads zeros rather than somebody else''s party (%s, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);
  execute 'reset role';
  delete from public.hosts where id = iv.host_id;

  -- AND IT IS STILL NOT A CLIENT DELETE. #73 changes who may ASK; it does not put a DELETE
  -- in anybody's hands, because the bytes have to go first through a service role or every
  -- photograph is stranded behind an `is_host()` that just went false.
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  delete from public.events where id = ce2.event_id;
  get diagnostics n = row_count;
  out := out || format('%s even the FOUNDER cannot DELETE the row herself (%s rows, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);
  execute 'reset role';

  -- `sole_host_events` TAKES A UID AND IS THEREFORE REVOKED FROM EVERY CLIENT ROLE. A
  -- function that both accepts a uid and is callable by a client is an enumeration oracle;
  -- `revoke ... from anon` alone is a silent no-op, which is why `public` is revoked too and
  -- why this is asserted rather than assumed.
  begin
    perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
    execute 'set local role authenticated';
    perform public.sole_host_events(cuid);
    execute 'reset role';
    out := out || format('FAIL a client can ask which events ANY uid holds alone');
  exception when others then
    execute 'reset role';
    out := out || format('%s sole_host_events is revoked from authenticated (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- AND THE EVENT ITSELF IS STILL UNDELETABLE FROM A CLIENT. #19 does not change that and
  -- must not: deletion goes through a service role that removes BYTES FIRST, so a client
  -- DELETE that worked would strand every photograph permanently (`hosts` cascades, so
  -- `is_host()` goes false and `event_photos_delete` can never admit anyone for that prefix
  -- again). The guard above this block already asserts it for ce2; this is the same claim
  -- after a deletion path exists to be confused with one.
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  delete from public.events where id = ce2.event_id;
  get diagnostics n = row_count;
  out := out || format('%s and a host still cannot DELETE the event herself (%s rows, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);
  execute 'reset role';

  delete from public.hosts where id = iv.host_id;

  ------------------------------------------------ WHAT A CUSTOMER TELLS US (#77)
  -- The channel that replaces TestFlight's the day the app ships. It is insert-only for
  -- every client role, capped per identity, and carries no name or address.
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  insert into public.feedback (auth_user_id, event_id, body, context)
  values (cuid, ce2.event_id, 'The join code would not take', '{"build":"14"}'::jsonb);
  get diagnostics n = row_count;
  out := out || format('%s a person can report a problem (%s rows, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  -- AS YOURSELF ONLY. Without the `with check` a client could file under somebody else's
  -- identity, which is how a complaint gets attributed to the person it is about.
  begin
    insert into public.feedback (auth_user_id, body) values (nuid, 'not mine to file');
    out := out || format('FAIL somebody can report AS another identity');
  exception when others then
    out := out || format('%s and cannot file under somebody else (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- AND NOBODY CAN READ THE QUEUE. No select policy at all, the `guests` shape: a queue a
  -- guest could read is a list of other people's complaints.
  select count(*) into n from public.feedback;
  out := out || format('%s and nobody can read what anyone else reported (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  -- THE CAP IS IN THE DATABASE, because the publishable key is in the bundle and a client
  -- is not obliged to run our rate limiting.
  begin
    for i in 1..8 loop
      insert into public.feedback (auth_user_id, body) values (cuid, format('report %s', i));
    end loop;
    out := out || format('FAIL one identity filled the tracker unchecked');
  exception when others then
    out := out || format('%s and one identity cannot fill the tracker (%s)',
                         case when sqlstate = '54023' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- A SCREENSHOT PATH CANNOT TRAVERSE OUT OF ITS BUCKET, and this is not theoretical:
  -- `pnpm feedback:app` interpolates this column into a storage URL and fetches it as the
  -- SERVICE ROLE, then commits the bytes to the repository. Free text here would let a
  -- reporter name `../event-photos/<event>/<photo>.jpg` and have us publish a guest's
  -- private photograph. Found by a security review of the commit that shipped it.
  -- TWO GUARDS, AND THEY CATCH DIFFERENT THINGS -- so they are tested separately rather
  -- than by one insert that any of them could refuse. A BEFORE trigger runs ahead of a
  -- CHECK constraint, so a single case would only ever exercise whichever fires first.
  --
  -- ONE: climbing out by the PREFIX. The trigger sees `..` is not this identity.
  begin
    insert into public.feedback (auth_user_id, body, screenshot_path)
    values (cuid, 'traversal', '../event-photos/' || ce2.event_id::text || '/x.jpg');
    out := out || format('FAIL a screenshot path can climb out of the feedback bucket');
  exception when others then
    out := out || format('%s a screenshot path cannot climb out by its prefix (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- TWO: climbing out from INSIDE a correct prefix, which the ownership check waves
  -- through -- `split_part` on the first segment says this identity, and the rest of the
  -- string is still a traversal. Only the shape constraint sees it.
  begin
    insert into public.feedback (auth_user_id, body, screenshot_path)
    values (cuid, 'traversal 2', cuid::text || '/../../event-photos/x.jpg');
    out := out || format('FAIL a screenshot path can climb out from inside its own prefix');
  exception when others then
    out := out || format('%s nor from inside its own prefix (%s)',
                         case when sqlstate = '23514' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- AND THE SHAPE ALONE IS NOT ENOUGH. A well-formed path under SOMEBODY ELSE'S identity
  -- passes the CHECK constraint and is still a read of their folder, because the service
  -- role is allowed everywhere regardless of what RLS tells a client.
  begin
    insert into public.feedback (auth_user_id, body, screenshot_path)
    values (cuid, 'not mine', nuid::text || '/' || gen_random_uuid()::text || '.jpg');
    out := out || format('FAIL a well-formed path under another identity was accepted');
  exception when others then
    out := out || format('%s and cannot name a well-formed path that is not theirs (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- The honest one still works.
  insert into public.feedback (auth_user_id, body, screenshot_path)
  values (cuid, 'with a picture', cuid::text || '/' || gen_random_uuid()::text || '.jpg');
  get diagnostics n = row_count;
  out := out || format('%s and their own well-formed path is accepted (%s rows, want 1)',
                       case when n = 1 then 'PASS' else 'FAIL' end, n);

  -- A PICTURE GOES UNDER YOUR OWN PREFIX AND NOBODY ELSE'S (#77). The path is
  -- `{auth_user_id}/{uuid}.jpg`, the same shape `event-photos` uses with the event id, and
  -- it is the only thing an INSERT can check -- there is no row to join to yet.
  begin
    insert into storage.objects (bucket_id, name, owner)
    values ('feedback', cuid::text || '/shot.jpg', cuid);
    out := out || format('%s a reporter can attach a picture under their own prefix', 'PASS');
  exception when others then
    out := out || format('FAIL a reporter cannot attach a picture at all (%s)', sqlstate);
  end;

  begin
    insert into storage.objects (bucket_id, name, owner)
    values ('feedback', nuid::text || '/not-mine.jpg', cuid);
    out := out || format('FAIL a reporter can write under SOMEBODY ELSE''S prefix');
  exception when others then
    out := out || format('%s and not under somebody else''s (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- AND NOBODY CAN LIST THE FOLDER. No select policy at all: a bucket any authenticated
  -- caller could read is every screenshot anybody ever sent us.
  select count(*) into n from storage.objects where bucket_id = 'feedback';
  out := out || format('%s and cannot read what anyone else attached (%s, want 0)',
                       case when n = 0 then 'PASS' else 'FAIL' end, n);

  execute 'reset role';
  -- NO CLEANUP FOR THE STORAGE ROWS, and trying is what aborts this block:
  -- `storage.protect_delete()` refuses every direct SQL delete on `storage.objects` before
  -- RLS is even consulted -- for the owner as much as for a guest, which this file already
  -- asserts elsewhere. Nothing commits anyway; the closing RAISE is the whole design.
  delete from public.feedback where auth_user_id in (cuid, nuid);

  ------------------------------------------------------------- SPEC 002: CHOOSING A PLAN
  -- One door, founder-only, held open by the beta switch. `events.tier` stays outside every
  -- grant (asserted elsewhere); this is the function that changes it.
  execute 'reset role';
  -- The seeded hosts at eid were inserted directly, so none carries `founder`; only
  -- `create_event` writes it. Mark huid as the founder for this section and unmark after.
  update public.hosts set founder = true where event_id = eid and auth_user_id = huid;
  fuid := huid;
  select tier into otier from public.events where id = eid;

  perform set_config('request.jwt.claims', json_build_object('sub',guid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    perform public.set_event_tier(eid, 'event');
    out := out || 'FAIL a guest can change the plan';
  exception when others then
    out := out || format('%s a guest cannot change the plan (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  perform set_config('request.jwt.claims', json_build_object('sub',nuid,'role','authenticated')::text, true);
  begin
    perform public.set_event_tier(eid, 'event');
    out := out || 'FAIL a stranger can change the plan';
  exception when others then
    out := out || format('%s nor can somebody who is not at the party (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  perform set_config('request.jwt.claims', json_build_object('sub',fuid,'role','authenticated')::text, true);
  begin
    perform public.set_event_tier(eid, 'platinum');
    out := out || 'FAIL the founder can pick a plan the ladder does not have';
  exception when others then
    out := out || format('%s a plan the ladder does not have is refused (%s)',
                         case when sqlstate = '22023' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  rtier := public.set_event_tier(eid, 'event');
  execute 'reset role';
  select tier into rtier from public.events where id = eid;
  out := out || format('%s the founder moves her party onto the event plan during the beta (%s)',
                       case when rtier = 'event' then 'PASS' else 'FAIL' end, rtier);

  -- CLOSE THE BETA, and the same founder is refused with the code the client maps to a
  -- sentence. This is the branch the purchase path will one day open; it must be reachable.
  update public.app_settings set value = 'false'::jsonb where key = 'beta_open';
  perform set_config('request.jwt.claims', json_build_object('sub',fuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    perform public.set_event_tier(eid, 'party');
    out := out || 'FAIL a closed beta still hands out plans';
  exception when others then
    out := out || format('%s with the beta closed the founder is refused, plans are not for sale (%s)',
                         case when sqlstate = '55000' then 'PASS' else 'FAIL' end, sqlstate);
  end;
  execute 'reset role';
  update public.app_settings set value = 'true'::jsonb where key = 'beta_open';
  update public.events set tier = otier where id = eid;
  update public.hosts set founder = false where event_id = eid and auth_user_id = huid;

  ------------------------------------------------------- 2026-09-23 REVIEW: GRANTS SAY WHICH COLUMNS
  -- Every assertion here is a refusal that used to be an acceptance. A policy says WHO may
  -- write; these are the column grants, triggers and checks that say WHAT, on the tables
  -- that had only the first half. Each was reachable by an anonymous session.

  -- A GUEST CANNOT FILE A SONG ALREADY ACCEPTED. `requests_insert` admitted the row and
  -- nothing constrained `status`/`vote_count`: past moderation, first in play_next.
  perform set_config('request.jwt.claims', json_build_object('sub',guid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    insert into public.song_requests (event_id, title, artist, requested_by_guest_id, requested_by_name, status, vote_count)
    values (eid, 'Forged', 'Nobody', public.my_guest_id(eid), 'Ada', 'accepted', 99999);
    out := out || 'FAIL a guest can insert a song request as accepted with 99999 votes';
  exception when others then
    out := out || format('%s a guest cannot name status or vote_count on a request (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- AND THE NAME ON A REQUEST IS THE SEAT'S. The payload said 'Impostor'; the row says Ada.
  insert into public.song_requests (event_id, title, artist, requested_by_guest_id, requested_by_name)
  values (eid, 'Named by the seat', 'Test', public.my_guest_id(eid), 'Impostor');
  -- Compared against the SEAT ROW, not a literal: an earlier assertion renamed this guest.
  execute 'reset role';
  select r.requested_by_name = g.nickname and r.requested_by_name <> 'Impostor' into pin
    from public.song_requests r join public.guests g on g.id = r.requested_by_guest_id
   where r.event_id = eid and r.title = 'Named by the seat';
  out := out || format('%s a request carries the guest''s own nickname, not the payload''s',
                       case when pin then 'PASS' else 'FAIL' end);
  perform set_config('request.jwt.claims', json_build_object('sub',guid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  -- A PHOTO CANNOT NAME BYTES IN ANOTHER EVENT. The sweep deletes what rows name.
  begin
    insert into public.photos (id,event_id,folder_id,uploaded_by_guest_id,uploaded_by_name,hue,storage_path)
    values (gen_random_uuid(), eid, fid, public.my_guest_id(eid), 'Ada', 1, eid2||'/victim.jpg');
    out := out || 'FAIL a photo row can point at another event''s bytes';
  exception when others then
    out := out || format('%s a photo row cannot name a path outside its own event (%s)',
                         case when sqlstate = '23514' then 'PASS' else 'FAIL' end, sqlstate);
  end;
  begin
    insert into public.photos (id,event_id,folder_id,uploaded_by_guest_id,uploaded_by_name,hue,storage_path)
    values (gen_random_uuid(), eid, fid, public.my_guest_id(eid), 'Ada', 1, eid||'/../'||eid2||'/x.jpg');
    out := out || 'FAIL a photo path can traverse';
  exception when others then
    out := out || format('%s nor traverse out of it (%s)',
                         case when sqlstate = '23514' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- AND THE UPLOADER'S NAME COMES FROM HER SEAT. Payload says 'Impostor', row says Ada.
  spho := gen_random_uuid();
  insert into public.photos (id,event_id,folder_id,uploaded_by_guest_id,uploaded_by_name,hue,storage_path)
  values (spho, eid, fid, public.my_guest_id(eid), 'Impostor', 1, eid||'/'||spho||'.jpg');
  execute 'reset role';
  select p.uploaded_by_name = g.nickname and p.uploaded_by_name <> 'Impostor' into pin
    from public.photos p join public.guests g on g.id = p.uploaded_by_guest_id where p.id = spho;
  out := out || format('%s a photo carries the uploader''s own nickname, not the payload''s',
                       case when pin then 'PASS' else 'FAIL' end);
  perform set_config('request.jwt.claims', json_build_object('sub',guid,'role','authenticated')::text, true);
  execute 'set local role authenticated';

  -- A HOST APPROVES OR HIDES; SHE DOES NOT RENAME THE BYTES.
  perform set_config('request.jwt.claims', json_build_object('sub',huid,'role','authenticated')::text, true);
  begin
    update public.photos set storage_path = eid||'/renamed.jpg' where id = spho;
    out := out || 'FAIL a host can rewrite storage_path';
  exception when others then
    out := out || format('%s a host cannot rewrite a photo''s storage_path (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- THE AUTHOR OF AN ANNOUNCEMENT IS THE SEAT THAT SENT IT. Forged author fields, a fake
  -- seen_count and a back-dated created_at all arrive; the row records her own seat, 0, now.
  -- No `id` in the payload: the app lets the default mint it, and the grant says so.
  insert into public.broadcasts (event_id, author_host_id, author_name, author_role_label, kind, body, pinned)
  values (eid, gen_random_uuid(), 'The Founder', 'Bride', 'announcement', 'forged author', false);
  execute 'reset role';
  select h.id into hst from public.hosts h where h.event_id = eid and h.auth_user_id = huid limit 1;
  select author_host_id = hst and seen_count = 0 and created_at > now() - interval '1 minute' into pin
    from public.broadcasts where event_id = eid and body = 'forged author';
  out := out || format('%s an announcement is stamped with the sender''s own seat, seen by 0, dated now',
                       case when pin then 'PASS' else 'FAIL' end);
  perform set_config('request.jwt.claims', json_build_object('sub',huid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    insert into public.broadcasts (event_id, author_host_id, author_name, author_role_label, kind, body, pinned, seen_count)
    values (eid, hst, 'x', 'x', 'announcement', 'naming seen_count', false, 40);
    out := out || 'FAIL a host can name seen_count on insert';
  exception when others then
    out := out || format('%s and cannot name seen_count at all (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- INVITEES: the two columns the update grant protects are not writable on insert either.
  begin
    insert into public.invitees (event_id, email, invited_at) values (eid, 'x@example.com', now());
    out := out || 'FAIL a host can stamp invited_at on insert';
  exception when others then
    out := out || format('%s a host cannot stamp invited_at on insert (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;

  -- THE ALBUM CAP IS THE DATABASE'S. Pin the tier's cap to what the event already holds and
  -- the next upload is refused -- as postgres, because tier_limits is writable by nobody else.
  execute 'reset role';
  select count(*) into n from public.photos where event_id = eid;
  update public.tier_limits set max_photos = n where tier = (select tier from public.events where id = eid);
  perform set_config('request.jwt.claims', json_build_object('sub',guid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    insert into public.photos (id,event_id,folder_id,uploaded_by_guest_id,uploaded_by_name,hue,storage_path)
    values (gen_random_uuid(), eid, fid, public.my_guest_id(eid), 'Ada', 1, null);
    out := out || 'FAIL a full album still takes a photo';
  exception when others then
    out := out || format('%s a full album refuses the next photo in the database, not the client (%s)',
                         case when sqlstate = '54023' then 'PASS' else 'FAIL' end, sqlstate);
  end;
  execute 'reset role';
  update public.tier_limits set max_photos = null where tier = (select tier from public.events where id = eid);

  -- FEEDBACK: the clock is the server's and the party is one you are in.
  perform set_config('request.jwt.claims', json_build_object('sub',cuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    insert into public.feedback (auth_user_id, body, created_at) values (cuid, 'back-dated', now() - interval '2 hours');
    out := out || 'FAIL a reporter can back-date a report';
  exception when others then
    out := out || format('%s a reporter cannot name created_at, so the hourly cap cannot be dodged (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;
  begin
    insert into public.feedback (auth_user_id, body, event_id) values (cuid, 'about a party I am not in', eid);
    out := out || 'FAIL a report can name a party the reporter is not in';
  exception when others then
    out := out || format('%s a report cannot name a party the reporter is not in (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;
  begin
    insert into public.feedback (auth_user_id, body, context) values (cuid, 'huge', jsonb_build_object('x', repeat('a', 5000)));
    out := out || 'FAIL a report can carry an unbounded context';
  exception when others then
    out := out || format('%s a report''s context is bounded (%s)',
                         case when sqlstate = '23514' then 'PASS' else 'FAIL' end, sqlstate);
  end;
  execute 'reset role';
  delete from public.feedback where auth_user_id = cuid;

  -- #89 THE WRONG-CODE BUDGET. A fresh identity, so nothing above has spent any of it.
  insert into auth.users (id, instance_id, aud, role, email, is_anonymous, created_at, updated_at)
  values (zuid,'00000000-0000-0000-0000-000000000000','authenticated','authenticated',null,true,now(),now());
  perform set_config('request.jwt.claims', json_build_object('sub',zuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    perform public.join_event('NOPE88', 'Zed');
    out := out || format('FAIL a legacy miss raised nothing');
  exception when others then
    out := out || format('%s with the legacy switch on, a two-argument miss still raises P0002 for build 17 (%s)',
                         case when sqlstate = 'P0002' then 'PASS' else 'FAIL' end, sqlstate);
  end;
  g1 := public.join_event('NOPE88', 'Zed', true);
  out := out || format('%s a counted miss returns null instead of raising', case when g1 is null then 'PASS' else 'FAIL' end);
  begin
    select count(*) into n from public.code_attempts;
    out := out || format('FAIL a client can read the wrong-code counter');
  exception when others then
    out := out || format('%s a client cannot read the wrong-code counter (%s)', case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;
  select count(*) into n from public.event_preview('TEST02');
  execute 'reset role';
  select misses into m from public.code_attempts where auth_user_id = zuid;
  out := out || format('%s a hit is never charged, and the legacy raise was not counted (misses %s, want 1)', case when m = 1 then 'PASS' else 'FAIL' end, m);
  perform set_config('request.jwt.claims', json_build_object('sub',zuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  for i in 1..19 loop
    perform public.event_preview('NOPE77');
  end loop;
  begin
    perform public.event_preview('TEST02');
    out := out || format('FAIL over budget, a preview was still answered');
  exception when sqlstate 'PGRST' then
    out := out || format('%s after twenty misses a preview is refused, even for a real code (%s)',
                         case when sqlerrm like '%too_many_codes%' then 'PASS' else 'FAIL' end, sqlerrm);
  end;
  begin
    perform public.join_event('TEST02', 'Zed', true);
    out := out || format('FAIL over budget, a join was still answered');
  exception when sqlstate 'PGRST' then
    out := out || format('%s the budget is shared: join_event is refused too (%s)',
                         case when sqlerrm like '%too_many_codes%' then 'PASS' else 'FAIL' end, left(sqlerrm, 40));
  end;
  begin
    perform public.join_event('NOPE88', 'Zed');
    out := out || format('FAIL over budget, the legacy path still answered');
  exception when sqlstate 'PGRST' then
    out := out || format('PASS the refusal comes before the lookup, so the legacy path is refused too');
  when others then
    out := out || format('FAIL over budget, the legacy path answered %s instead of the refusal', sqlstate);
  end;
  execute 'reset role';
  update public.code_attempts set window_start = now() - interval '61 minutes' where auth_user_id = zuid;
  perform set_config('request.jwt.claims', json_build_object('sub',zuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  select count(*) into n from public.event_preview('TEST02');
  out := out || format('%s an hour on, the budget is back (got %s row, want 1)', case when n = 1 then 'PASS' else 'FAIL' end, n);
  perform public.event_preview('NOPE77');
  execute 'reset role';
  select misses into m from public.code_attempts where auth_user_id = zuid;
  out := out || format('%s a miss after the window restarts the count at one (misses %s)', case when m = 1 then 'PASS' else 'FAIL' end, m);
  -- THE CUTOVER: with the switch off, nobody gets the raise, and claim_host stops telling a
  -- missing code from a wrong key.
  update public.app_settings set value = 'false'::jsonb where key = 'legacy_code_errors';
  perform set_config('request.jwt.claims', json_build_object('sub',zuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  g1 := public.join_event('NOPE88', 'Zed');
  out := out || format('%s with the switch off, a two-argument miss is counted and returns null', case when g1 is null then 'PASS' else 'FAIL' end);
  begin
    perform public.claim_host('NOPE88', 'ABCD-EFGH-JKLM');
    out := out || format('FAIL claim_host accepted an unknown code');
  exception when others then
    out := out || format('%s with the switch off, claim_host answers an unknown code as a bad key (%s)',
                         case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;
  execute 'reset role';
  update public.app_settings set value = 'true'::jsonb where key = 'legacy_code_errors';

  -- THE STANDING DEMO PARTY (.TECH No Excuses). A stranger walks in with no code typed, so what
  -- they can reach is the whole of the safety argument. demo_reset() is the only thing that
  -- makes it, and it must be a thing no client can call.
  perform set_config('request.jwt.claims', json_build_object('sub',zuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    perform public.demo_reset();
    out := out || 'FAIL a signed-in client could call demo_reset';
  exception when others then
    out := out || format('%s a client cannot call demo_reset (%s)', case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;
  execute 'reset role';
  perform public.demo_reset();
  select count(*) into n from public.events e
   where e.code = public.demo_event_code() and e.photo_moderation and e.tier = 'event';
  out := out || format('%s the reset makes the demo party with photo approval on (%s)', case when n = 1 then 'PASS' else 'FAIL' end, n);
  select count(*) into n from public.hosts h join public.events e on e.id = h.event_id where e.code = public.demo_event_code();
  out := out || format('%s nobody holds the host seat of the demo party (%s seats)', case when n = 0 then 'PASS' else 'FAIL' end, n);
  select count(*) into n from public.schedule_items s join public.events e on e.id = s.event_id where e.code = public.demo_event_code();
  out := out || format('%s the demo party starts with its three-row run of show (%s)', case when n = 3 then 'PASS' else 'FAIL' end, n);
  perform set_config('request.jwt.claims', json_build_object('sub',zuid,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  g1 := public.join_event(public.demo_event_code(), 'Guest 0001', true);
  out := out || format('%s a stranger joins the demo party with its public code', case when g1 is not null then 'PASS' else 'FAIL' end);
  for i in 1..3 loop
    insert into public.photos (id,event_id,folder_id,uploaded_by_guest_id,uploaded_by_name,hue,storage_path)
    select gen_random_uuid(), e.id, e.active_folder_id, g1, 'Guest 0001', i, null
      from public.events e where e.code = public.demo_event_code();
  end loop;
  begin
    insert into public.photos (id,event_id,folder_id,uploaded_by_guest_id,uploaded_by_name,hue,storage_path)
    select gen_random_uuid(), e.id, e.active_folder_id, g1, 'Guest 0001', 4, null
      from public.events e where e.code = public.demo_event_code();
    out := out || 'FAIL one stranger sent a fourth photo to the demo party';
  exception when others then
    out := out || format('%s one stranger is held to three photos in the demo party (%s)', case when sqlstate = '54023' then 'PASS' else 'FAIL' end, sqlstate);
  end;
  begin
    insert into public.broadcasts (event_id, author_name, author_role_label, kind, body)
    select e.id, 'Guest 0001', 'Host', 'announcement', 'free pizza' from public.events e where e.code = public.demo_event_code();
    out := out || 'FAIL a stranger posted an announcement in the demo party';
  exception when others then
    out := out || format('%s a stranger cannot post an announcement in the demo party (%s)', case when sqlstate in ('42501','P0001') then 'PASS' else 'FAIL' end, sqlstate);
  end;
  begin
    insert into public.schedule_items (event_id, position, time_label, title)
    select e.id, 9, 'Now', 'mine' from public.events e where e.code = public.demo_event_code();
    out := out || 'FAIL a stranger edited the run of show in the demo party';
  exception when others then
    out := out || format('%s a stranger cannot edit the demo party''s run of show (%s)', case when sqlstate = '42501' then 'PASS' else 'FAIL' end, sqlstate);
  end;
  execute 'reset role';
  perform public.demo_reset();
  select count(*) into n from public.guests g join public.events e on e.id = g.event_id where e.code = public.demo_event_code();
  out := out || format('%s the next reset clears the stranger''s seat (%s guests)', case when n = 0 then 'PASS' else 'FAIL' end, n);
  select count(*) into n from public.song_requests s join public.events e on e.id = s.event_id where e.code = public.demo_event_code();
  out := out || format('%s the next reset restores exactly the three seeded songs (%s)', case when n = 3 then 'PASS' else 'FAIL' end, n);

  select count(*) into fails from unnest(out) x where x like 'FAIL%';
  raise exception using message =
    format('%s FAILURE(S). %s', fails, array_to_string(out, E'\n  '));
end $$;
