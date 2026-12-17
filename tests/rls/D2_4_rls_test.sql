-- RLS test for PulseFit. Run from the project folder, on a test copy:
--   psql -d pf -f D2_1_schema.sql -f D3_1_seed.sql            (empty database; D3_1_seed.sql prints a lot)
--   psql -d pf -f tests/rls/D2_2_auth_stub.sql           (local PostgreSQL only; Supabase has auth already)
--   psql -d pf -f D2_3_rls.sql -f D3_2_seed_rls_demo.sql
--   psql -d pf -f tests/rls/D2_4_rls_test.sql
-- Every check prints PASS, or stops with the failed check. Each part runs in a
-- transaction that is rolled back, so the data stays as it was.
\set ON_ERROR_STOP on
\set QUIET on
SET client_min_messages = notice;

-- Expected numbers and ids, read as the table owner (RLS does not apply to the owner).
-- Member "1" below is whoever D3_2_seed_rls_demo.sql linked to login a1 (a member with bookings and check-ins).
SELECT set_config('pftest.m1', (SELECT member_id FROM pulsefit.member WHERE auth_user_id = 'a0000000-0000-0000-0000-0000000000a1')::text, false);
SELECT set_config('pftest.e', json_build_object(
  'n_member',   (SELECT count(*) FROM pulsefit.member),
  'n_card',     (SELECT count(*) FROM pulsefit.card),
  'n_membership',(SELECT count(*) FROM pulsefit.membership),
  'n_session',  (SELECT count(*) FROM pulsefit.class_session),
  'n_booking',  (SELECT count(*) FROM pulsefit.booking),
  'n_checkin',  (SELECT count(*) FROM pulsefit.check_in),
  'm1_card',    (SELECT count(*) FROM pulsefit.card WHERE member_id = current_setting('pftest.m1')::int),
  'm1_membership',(SELECT count(*) FROM pulsefit.membership WHERE member_id = current_setting('pftest.m1')::int),
  'm1_booking', (SELECT count(*) FROM pulsefit.booking WHERE member_id = current_setting('pftest.m1')::int),
  'm1_checkin', (SELECT count(*) FROM pulsefit.check_in WHERE card_id IN (SELECT card_id FROM pulsefit.card WHERE member_id = current_setting('pftest.m1')::int)),
  't1_booking', (SELECT count(*) FROM pulsefit.booking b JOIN pulsefit.class_session s USING (class_session_id) WHERE s.trainer_id = 1),
  't1_roster',  (SELECT count(*) FROM pulsefit.booking b JOIN pulsefit.class_session s USING (class_session_id) WHERE s.trainer_id = 1 AND b.status <> 'cancelled'),
  'loc1_booking',(SELECT count(*) FROM pulsefit.booking b JOIN pulsefit.class_session s USING (class_session_id) WHERE s.location_id = 1),
  'loc1_checkin',(SELECT count(*) FROM pulsefit.check_in WHERE location_id = 1),
  'other_checkin',(SELECT count(*) FROM pulsefit.check_in WHERE location_id <> 1),
  't1_booking_id', (SELECT b.booking_id FROM pulsefit.booking b JOIN pulsefit.class_session s USING (class_session_id) WHERE s.trainer_id = 1 AND b.status <> 'cancelled' LIMIT 1),
  'other_booking_id', (SELECT b.booking_id FROM pulsefit.booking b JOIN pulsefit.class_session s USING (class_session_id) WHERE s.trainer_id <> 1 AND b.status <> 'cancelled' LIMIT 1),
  'loc2_session', (SELECT class_session_id FROM pulsefit.class_session WHERE location_id = 2 LIMIT 1),
  'monthly_plan', (SELECT plan_id FROM pulsefit.membership_plan WHERE plan_type = 'monthly' LIMIT 1),
  'pack_plan',    (SELECT plan_id FROM pulsefit.membership_plan WHERE plan_type = 'class_pack' LIMIT 1)
)::text, false);

\echo '--- 1. member (login of member 1)'
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"a0000000-0000-0000-0000-0000000000a1"}', true);
DO $$
DECLARE e json := current_setting('pftest.e')::json; n int;
BEGIN
  SELECT count(*) INTO n FROM pulsefit.member;
  ASSERT n = 1, 'member sees only their own member row, saw ' || n;
  RAISE NOTICE 'PASS member sees only their own row in member';
  SELECT count(*) INTO n FROM pulsefit.member WHERE member_id <> current_setting('pftest.m1')::int;
  ASSERT n = 0, 'member sees other members';
  SELECT count(*) INTO n FROM pulsefit.card;       ASSERT n = (e->>'m1_card')::int, 'cards: ' || n;
  SELECT count(*) INTO n FROM pulsefit.membership; ASSERT n = (e->>'m1_membership')::int, 'memberships: ' || n;
  SELECT count(*) INTO n FROM pulsefit.booking;    ASSERT n = (e->>'m1_booking')::int, 'bookings: ' || n;
  SELECT count(*) INTO n FROM pulsefit.check_in;   ASSERT n = (e->>'m1_checkin')::int, 'check-ins: ' || n;
  RAISE NOTICE 'PASS member sees only their own cards, memberships, bookings and check-ins';
  SELECT count(*) INTO n FROM pulsefit.trainer;    ASSERT n = 0, 'member reads trainer contact details';
  SELECT count(*) INTO n FROM pulsefit.staff;      ASSERT n = 0, 'member reads staff';
  RAISE NOTICE 'PASS member cannot read trainer or staff rows';
  SELECT count(*) INTO n FROM pulsefit.class_session; ASSERT n = (e->>'n_session')::int, 'timetable: ' || n;
  SELECT count(*) INTO n FROM pulsefit.v_trainer_name; ASSERT n > 0, 'trainer names not visible';
  RAISE NOTICE 'PASS member sees the whole timetable and the trainer names';
  UPDATE pulsefit.member SET phone = '+971509990000' WHERE member_id = current_setting('pftest.m1')::int;
  GET DIAGNOSTICS n = ROW_COUNT; ASSERT n = 0, 'member changed their own member row';
  UPDATE pulsefit.booking SET status = 'attended', marked_at = now();
  GET DIAGNOSTICS n = ROW_COUNT; ASSERT n = 0, 'member marked a booking';
  UPDATE pulsefit.class_session SET capacity = 99;
  GET DIAGNOSTICS n = ROW_COUNT; ASSERT n = 0, 'member changed a class';
  RAISE NOTICE 'PASS member cannot change member, booking or class rows (0 rows changed)';
  BEGIN UPDATE pulsefit.class_session SET booked_count = 0; RAISE EXCEPTION 'booked_count was writable';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN UPDATE pulsefit.membership SET classes_left = 99; RAISE EXCEPTION 'classes_left was writable';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  RAISE NOTICE 'PASS booked_count and classes_left cannot be written directly (permission denied)';
  BEGIN INSERT INTO pulsefit.booking(class_session_id, member_id, membership_id) VALUES (1, 1, 1); RAISE EXCEPTION 'direct booking insert worked';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN INSERT INTO pulsefit.member(full_name, phone, email) VALUES ('x', '+971500000001', 'x@example.com'); RAISE EXCEPTION 'member inserted a member';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  RAISE NOTICE 'PASS member cannot insert a booking or a member directly';
END $$;
ROLLBACK;

\echo '--- 2. a login that belongs to nobody'
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"e0000000-0000-0000-0000-0000000000e1"}', true);
DO $$
DECLARE n int;
BEGIN
  SELECT count(*) INTO n FROM pulsefit.member;  ASSERT n = 0, 'stranger sees members';
  SELECT count(*) INTO n FROM pulsefit.booking; ASSERT n = 0, 'stranger sees bookings';
  SELECT count(*) INTO n FROM pulsefit.check_in; ASSERT n = 0, 'stranger sees check-ins';
  RAISE NOTICE 'PASS a login with no member, trainer or staff row sees no personal data';
  BEGIN PERFORM pulsefit.book_class(1, 1); RAISE EXCEPTION 'stranger booked a class';
  EXCEPTION WHEN SQLSTATE 'PF005' THEN NULL; END;
  RAISE NOTICE 'PASS book_class refuses a login that is not a member (PF005)';
END $$;
ROLLBACK;

\echo '--- 3. anon (not logged in)'
BEGIN;
SET LOCAL ROLE anon;
DO $$
BEGIN
  BEGIN PERFORM count(*) FROM pulsefit.member; RAISE EXCEPTION 'anon read member';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  RAISE NOTICE 'PASS anon has no access to the schema';
END $$;
ROLLBACK;

\echo '--- 4. trainer 1'
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"a0000000-0000-0000-0000-0000000000b1"}', true);
DO $$
DECLARE e json := current_setting('pftest.e')::json; n int; cols int;
BEGIN
  SELECT count(*) INTO n FROM pulsefit.member; ASSERT n = 0, 'trainer reads the member table, saw ' || n;
  RAISE NOTICE 'PASS trainer cannot read the member table (no phone, no email)';
  SELECT count(*) INTO n FROM pulsefit.v_trainer_roster; ASSERT n = (e->>'t1_roster')::int, 'roster: ' || n || ' expected ' || (e->>'t1_roster');
  SELECT count(*) INTO n FROM pulsefit.v_trainer_roster WHERE member_name IS NULL; ASSERT n = 0, 'roster without names';
  SELECT count(*) INTO cols FROM information_schema.columns WHERE table_schema = 'pulsefit' AND table_name = 'v_trainer_roster' AND column_name IN ('phone', 'email');
  ASSERT cols = 0, 'roster has contact columns';
  RAISE NOTICE 'PASS trainer reads the roster of own classes with names only (% rows)', (e->>'t1_roster');
  SELECT count(*) INTO n FROM pulsefit.booking; ASSERT n = (e->>'t1_booking')::int, 'trainer bookings: ' || n;
  SELECT count(*) INTO n FROM pulsefit.trainer; ASSERT n = 1, 'trainer rows: ' || n;
  RAISE NOTICE 'PASS trainer sees bookings of own classes only, and only their own trainer row';
  UPDATE pulsefit.booking SET status = 'attended', marked_at = now() WHERE booking_id = (e->>'t1_booking_id')::bigint;
  GET DIAGNOSTICS n = ROW_COUNT; ASSERT n = 1, 'trainer could not mark own class';
  UPDATE pulsefit.booking SET status = 'attended', marked_at = now() WHERE booking_id = (e->>'other_booking_id')::bigint;
  GET DIAGNOSTICS n = ROW_COUNT; ASSERT n = 0, 'trainer marked another trainer''s class';
  RAISE NOTICE 'PASS trainer marks attendance in own class only';
  BEGIN UPDATE pulsefit.booking SET status = 'cancelled', cancelled_at = now() WHERE booking_id = (e->>'t1_booking_id')::bigint;
        RAISE EXCEPTION 'trainer cancelled a booking directly';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  RAISE NOTICE 'PASS trainer cannot cancel a booking (counter and pack would go wrong)';
END $$;
ROLLBACK;

\echo '--- 5. front desk, location 1'
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"a0000000-0000-0000-0000-0000000000c1"}', true);
DO $$
DECLARE e json := current_setting('pftest.e')::json; n int; mid int;
BEGIN
  SELECT count(*) INTO n FROM pulsefit.member; ASSERT n = (e->>'n_member')::int, 'front desk members: ' || n;
  SELECT count(*) INTO n FROM pulsefit.card;   ASSERT n = (e->>'n_card')::int, 'front desk cards: ' || n;
  RAISE NOTICE 'PASS front desk reads all members and cards (contact details)';
  SELECT count(*) INTO n FROM pulsefit.check_in; ASSERT n = (e->>'loc1_checkin')::int, 'front desk check-ins: ' || n;
  SELECT count(*) INTO n FROM pulsefit.check_in WHERE location_id <> 1; ASSERT n = 0, 'front desk sees another gym';
  SELECT count(*) INTO n FROM pulsefit.booking; ASSERT n = (e->>'loc1_booking')::int, 'front desk bookings: ' || n;
  RAISE NOTICE 'PASS front desk sees check-ins and bookings of their own gym only';
  INSERT INTO pulsefit.member(full_name, phone, email) VALUES ('Test Person', '+971509997771', 'test.person@example.com') RETURNING member_id INTO mid;
  UPDATE pulsefit.member SET phone = '+971509997772' WHERE member_id = mid;
  GET DIAGNOSTICS n = ROW_COUNT; ASSERT n = 1, 'front desk could not update';
  INSERT INTO pulsefit.card(member_id, card_number) VALUES (mid, 'PFTEST0001');
  INSERT INTO pulsefit.membership(member_id, plan_id, price_paid, starts_on, ends_on)
    VALUES (mid, (e->>'monthly_plan')::int, 0, current_date, current_date + 30);
  RAISE NOTICE 'PASS front desk registers a member, issues a card and sells a membership';
  BEGIN INSERT INTO pulsefit.membership(member_id, plan_id, price_paid, starts_on, ends_on, classes_left)
          VALUES (mid, (e->>'monthly_plan')::int, 0, current_date, current_date + 30, 3);
        RAISE EXCEPTION 'classes_left on a monthly plan was accepted';
  EXCEPTION WHEN check_violation THEN NULL; END;
  RAISE NOTICE 'PASS the classes_left trigger still works when front desk sells (it runs as the owner)';
  BEGIN INSERT INTO pulsefit.class_session(location_id, class_type_id, trainer_id, starts_at, ends_at, capacity)
          VALUES (1, 1, 16, now() + interval '40 days', now() + interval '40 days 1 hour', 10);
        RAISE EXCEPTION 'front desk created a class';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  SELECT count(*) INTO n FROM pulsefit.staff; ASSERT n = 1, 'front desk sees other staff: ' || n;
  RAISE NOTICE 'PASS front desk cannot schedule classes and sees only their own staff row';
END $$;
ROLLBACK;

\echo '--- 6. location manager, location 1 (and 2)'
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"a0000000-0000-0000-0000-0000000000c2"}', true);
DO $$
DECLARE e json := current_setting('pftest.e')::json; n int;
BEGIN
  INSERT INTO pulsefit.class_session(location_id, class_type_id, trainer_id, starts_at, ends_at, capacity)
    VALUES (1, 1, 16, now() + interval '40 days', now() + interval '40 days 1 hour', 10);
  RAISE NOTICE 'PASS manager schedules a class at their own gym';
  BEGIN INSERT INTO pulsefit.class_session(location_id, class_type_id, trainer_id, starts_at, ends_at, capacity)
          VALUES (2, 1, 15, now() + interval '41 days', now() + interval '41 days 1 hour', 10);
        RAISE EXCEPTION 'manager created a class at another gym';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  UPDATE pulsefit.class_session SET capacity = 40 WHERE class_session_id = (e->>'loc2_session')::int;
  GET DIAGNOSTICS n = ROW_COUNT; ASSERT n = 0, 'manager changed a class of another gym';
  RAISE NOTICE 'PASS manager cannot create or change classes of another gym';
  SELECT count(*) INTO n FROM pulsefit.booking; ASSERT n = (e->>'loc1_booking')::int, 'manager bookings: ' || n;
  SELECT count(*) INTO n FROM pulsefit.member;  ASSERT n = (e->>'n_member')::int, 'manager members: ' || n;
  RAISE NOTICE 'PASS manager sees bookings of own gym and all members';
END $$;
ROLLBACK;

\echo '--- 7. head office'
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"a0000000-0000-0000-0000-0000000000c4"}', true);
DO $$
DECLARE e json := current_setting('pftest.e')::json; n int;
BEGIN
  SELECT count(*) INTO n FROM pulsefit.member; ASSERT n = 0, 'head office reads contact details, saw ' || n;
  SELECT count(*) INTO n FROM pulsefit.trainer; ASSERT n = 0, 'head office reads trainer contact details';
  SELECT count(*) INTO n FROM pulsefit.card;   ASSERT n = 0, 'head office reads cards';
  RAISE NOTICE 'PASS head office cannot read member, trainer or card tables (D1: contact details only front desk and managers)';
  SELECT count(*) INTO n FROM pulsefit.membership; ASSERT n = (e->>'n_membership')::int, 'head office memberships: ' || n;
  SELECT count(*) INTO n FROM pulsefit.booking;    ASSERT n = (e->>'n_booking')::int, 'head office bookings: ' || n;
  SELECT count(*) INTO n FROM pulsefit.check_in;   ASSERT n = (e->>'n_checkin')::int, 'head office check-ins: ' || n;
  RAISE NOTICE 'PASS head office reads all memberships, bookings and check-ins (churn, fill rate, peak hours)';
  UPDATE pulsefit.membership_plan SET price = price WHERE plan_id = (e->>'monthly_plan')::int;
  GET DIAGNOSTICS n = ROW_COUNT; ASSERT n = 1, 'head office could not edit a plan';
  INSERT INTO pulsefit.staff(auth_user_id, full_name, role, location_id) VALUES ('a0000000-0000-0000-0000-0000000000f1', 'New front desk', 'front_desk', 3);
  RAISE NOTICE 'PASS head office edits plans and manages staff';
  BEGIN INSERT INTO pulsefit.class_session(location_id, class_type_id, trainer_id, starts_at, ends_at, capacity)
          VALUES (1, 1, 16, now() + interval '40 days', now() + interval '40 days 1 hour', 10);
        RAISE EXCEPTION 'head office created a class';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  RAISE NOTICE 'PASS head office does not schedule classes (location managers do)';
END $$;
ROLLBACK;

\echo '--- 8. door reader (a system)'
BEGIN;
DO $$
DECLARE n int; ev uuid := gen_random_uuid(); t text; card_ok text; card_blocked text;
BEGIN
  -- test data, made as the owner: one card with a valid monthly or yearly membership, one blocked card
  SELECT c.card_number INTO card_ok FROM pulsefit.card c
   WHERE c.status = 'active'
     AND EXISTS (SELECT 1 FROM pulsefit.membership m JOIN pulsefit.membership_plan p USING (plan_id)
                  WHERE m.member_id = c.member_id AND p.plan_type <> 'class_pack'
                    AND (now() AT TIME ZONE 'Asia/Dubai')::date BETWEEN m.starts_on AND m.ends_on)
   ORDER BY c.card_id LIMIT 1;
  SELECT card_number INTO card_blocked FROM pulsefit.card WHERE card_number <> card_ok ORDER BY card_id LIMIT 1;
  UPDATE pulsefit.card SET status = 'blocked' WHERE card_number = card_blocked;
  PERFORM set_config('pftest.ok_card', card_ok, true);
  PERFORM set_config('pftest.blocked_card', card_blocked, true);
END $$;
SET LOCAL ROLE door_reader;
DO $$
DECLARE n int; ev uuid := gen_random_uuid(); t text;
  card_ok text := current_setting('pftest.ok_card'); card_blocked text := current_setting('pftest.blocked_card');
BEGIN
  -- no right on any table
  FOREACH t IN ARRAY ARRAY['card','membership','membership_plan','member','booking','class_session','check_in','trainer','staff','location'] LOOP
    BEGIN EXECUTE format('SELECT count(*) FROM pulsefit.%I', t); RAISE EXCEPTION 'door reader read %', t;
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  END LOOP;
  RAISE NOTICE 'PASS door reader has no right on any table (no cards, memberships, bookings, names)';
  BEGIN UPDATE pulsefit.card SET status = 'active'; RAISE EXCEPTION 'door reader changed a card';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN INSERT INTO pulsefit.check_in(card_id, location_id, swiped_at, result, reader_event_id) VALUES (1, 1, now(), 'allowed', gen_random_uuid());
        RAISE EXCEPTION 'door reader wrote the table directly';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  RAISE NOTICE 'PASS door reader cannot change cards or write check_in directly';
  BEGIN PERFORM pulsefit.my_member_id(); RAISE EXCEPTION 'door reader called a helper';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN PERFORM pulsefit.book_class(1, 1); RAISE EXCEPTION 'door reader booked';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  RAISE NOTICE 'PASS door reader can call only door_check() and record_swipe()';

  ASSERT pulsefit.door_check('no-such-card') = false, 'unknown card admitted';
  ASSERT pulsefit.door_check(card_blocked) = false, 'blocked card admitted';
  RAISE NOTICE 'PASS door_check refuses an unknown card and a blocked card';
  ASSERT pulsefit.door_check(card_ok) = true, 'valid monthly or yearly membership refused';
  RAISE NOTICE 'PASS door_check admits an active card with a valid monthly or yearly membership';

  ASSERT pulsefit.record_swipe(card_ok, 1, now(), 'allowed', ev) = true, 'first swipe not stored';
  ASSERT pulsefit.record_swipe(card_ok, 1, now(), 'allowed', ev) = false, 'a resent swipe was stored twice';
  ASSERT pulsefit.record_swipe('no-such-card', 1, now(), 'denied', gen_random_uuid()) IS NULL, 'swipe of an unknown card was stored';
  RESET ROLE;
  SELECT count(*) INTO n FROM pulsefit.check_in WHERE reader_event_id = ev; ASSERT n = 1, 'swipe rows: ' || n;
  RAISE NOTICE 'PASS record_swipe() stores a swipe by card number, a resent swipe once, an unknown card not at all';
END $$;
ROLLBACK;

\echo '--- 9. nightly analytics job (a system)'
BEGIN;
-- fixture as the owner: the old card of member 1 is blocked, a new card is issued, and it gets one swipe
DO $$
DECLARE m int := current_setting('pftest.m1')::int; old_ci bigint; new_ci bigint; new_card int;
BEGIN
  SELECT check_in_id INTO old_ci FROM pulsefit.check_in WHERE card_id IN (SELECT card_id FROM pulsefit.card WHERE member_id = m) ORDER BY check_in_id LIMIT 1;
  UPDATE pulsefit.card SET status = 'blocked' WHERE member_id = m AND status = 'active';
  INSERT INTO pulsefit.card(member_id, card_number, status) VALUES (m, 'TEST-REPLACED-CARD', 'active') RETURNING card_id INTO new_card;
  INSERT INTO pulsefit.check_in(card_id, location_id, swiped_at, result, reader_event_id) VALUES (new_card, 1, now(), 'allowed', gen_random_uuid()) RETURNING check_in_id INTO new_ci;
  PERFORM set_config('pftest.old_ci', old_ci::text, true);
  PERFORM set_config('pftest.new_ci', new_ci::text, true);
  PERFORM set_config('pftest.n_people', (SELECT count(DISTINCT k.member_id) FROM pulsefit.check_in c JOIN pulsefit.card k USING (card_id))::text, true);
END $$;
SET LOCAL ROLE analytics_job;
DO $$
DECLARE e json := current_setting('pftest.e')::json; n int;
BEGIN
  BEGIN PERFORM person_key FROM pulsefit.check_in_for_job LIMIT 1; RAISE EXCEPTION 'view worked without the key';
  EXCEPTION WHEN undefined_object THEN NULL; END;
  RAISE NOTICE 'PASS without the person key the view fails and returns no rows';
  PERFORM set_config('pulsefit.person_key', 'test-key', true);
  SELECT count(*) INTO n FROM pulsefit.check_in_for_job; ASSERT n = (e->>'n_checkin')::int + 1, 'job view rows: ' || n;
  SELECT count(*) INTO n FROM (SELECT v.location_id, l.name, v.swiped_at, v.result, v.reader_event_id, v.person_key FROM pulsefit.check_in_for_job v JOIN pulsefit.location l USING (location_id)) x;
  ASSERT n = (e->>'n_checkin')::int + 1, 'job join: ' || n;
  RAISE NOTICE 'PASS job reads all check-ins with the location name and a person key';
  SELECT count(DISTINCT person_key) INTO n FROM pulsefit.check_in_for_job; ASSERT n = current_setting('pftest.n_people')::int, 'distinct person keys: ' || n;
  SELECT count(DISTINCT person_key) INTO n FROM pulsefit.check_in_for_job WHERE check_in_id IN (current_setting('pftest.old_ci')::bigint, current_setting('pftest.new_ci')::bigint);
  ASSERT n = 1, 'old and new card of one member give ' || n || ' keys';
  RAISE NOTICE 'PASS one key per person: a replaced card keeps the key, so the person is counted once';
  PERFORM set_config('pulsefit.person_key', 'another-key', true);
  ASSERT (SELECT person_key FROM pulsefit.check_in_for_job WHERE check_in_id = current_setting('pftest.new_ci')::bigint) <> encode(hmac(current_setting('pftest.m1'), 'test-key', 'sha256'), 'hex'), 'key does not depend on the secret';
  RAISE NOTICE 'PASS a different secret gives a different key (the key is not a plain hash of the id)';
  BEGIN PERFORM 1 FROM pulsefit.check_in; RAISE EXCEPTION 'job read check_in';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN PERFORM 1 FROM pulsefit.card; RAISE EXCEPTION 'job read card';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN PERFORM 1 FROM pulsefit.member; RAISE EXCEPTION 'job read member';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN INSERT INTO pulsefit.check_in(card_id, location_id, swiped_at, result, reader_event_id) VALUES (1, 1, now(), 'allowed', gen_random_uuid());
        RAISE EXCEPTION 'job wrote check_in';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  RAISE NOTICE 'PASS job cannot read check_in, card or member directly, and writes nothing (matches D1 5.3: it sees a person key, no card_id, no names)';
END $$;
ROLLBACK;

\echo '--- 10. book_class and cancel_booking (demo members a1, a2, a3)'
BEGIN;
-- fixtures as the owner; ids from 900001 are kept apart from the seed
INSERT INTO pulsefit.class_session(class_session_id, location_id, class_type_id, trainer_id, starts_at, ends_at, capacity) VALUES
  (900001, 1, 1, 16, now() + interval '30 days', now() + interval '30 days 1 hour', 2),
  (900002, 1, 1, 15, now() + interval '31 days', now() + interval '31 days 1 hour', 5);
INSERT INTO pulsefit.membership(membership_id, member_id, plan_id, price_paid, starts_on, ends_on, classes_left)
SELECT 900001, (SELECT member_id FROM pulsefit.member WHERE auth_user_id = 'a0000000-0000-0000-0000-0000000000a1'), (current_setting('pftest.e')::json->>'monthly_plan')::int, 0, current_date - 1, current_date + 90, NULL
UNION ALL SELECT 900002, (SELECT member_id FROM pulsefit.member WHERE auth_user_id = 'a0000000-0000-0000-0000-0000000000a2'), (current_setting('pftest.e')::json->>'pack_plan')::int, 0, current_date - 1, current_date + 90, 1
UNION ALL SELECT 900003, (SELECT member_id FROM pulsefit.member WHERE auth_user_id = 'a0000000-0000-0000-0000-0000000000a3'), (current_setting('pftest.e')::json->>'monthly_plan')::int, 0, current_date - 1, current_date + 90, NULL;
SET LOCAL ROLE authenticated;
DO $$
DECLARE
  u1 text := '{"sub":"a0000000-0000-0000-0000-0000000000a1"}';
  u2 text := '{"sub":"a0000000-0000-0000-0000-0000000000a2"}';
  u3 text := '{"sub":"a0000000-0000-0000-0000-0000000000a3"}';
  b1 bigint; b2 bigint; b3 bigint; b2b bigint; bc int; left_ int; real int;
BEGIN
  PERFORM set_config('request.jwt.claims', u1, true);
  b1 := pulsefit.book_class(900001, 900001);
  SELECT booked_count INTO bc FROM pulsefit.class_session WHERE class_session_id = 900001; ASSERT bc = 1, 'count after first booking: ' || bc;
  RAISE NOTICE 'PASS member 1 books (monthly): booked_count 1';

  BEGIN PERFORM pulsefit.book_class(900001, 900001); RAISE EXCEPTION 'double booking accepted';
  EXCEPTION WHEN SQLSTATE 'PF003' THEN NULL; END;
  SELECT booked_count INTO bc FROM pulsefit.class_session WHERE class_session_id = 900001; ASSERT bc = 1, 'count after double booking: ' || bc;
  RAISE NOTICE 'PASS the same member booking the same class again is refused (PF003) and the counter stays 1';

  BEGIN PERFORM pulsefit.book_class(900001, 900002); RAISE EXCEPTION 'used the membership of another member';
  EXCEPTION WHEN SQLSTATE 'PF004' THEN NULL; END;
  SELECT booked_count INTO bc FROM pulsefit.class_session WHERE class_session_id = 900001; ASSERT bc = 1, 'count after wrong membership: ' || bc;
  RAISE NOTICE 'PASS using another member''s membership is refused (PF004) and nothing changes';

  PERFORM set_config('request.jwt.claims', u2, true);
  b2 := pulsefit.book_class(900001, 900002);
  SELECT classes_left INTO left_ FROM pulsefit.membership WHERE membership_id = 900002; ASSERT left_ = 0, 'pack after booking: ' || left_;
  SELECT booked_count INTO bc FROM pulsefit.class_session WHERE class_session_id = 900001; ASSERT bc = 2, 'count: ' || bc;
  RAISE NOTICE 'PASS member 2 books with the last class of a pack: pack 0, booked_count 2 (class now full)';

  PERFORM set_config('request.jwt.claims', u3, true);
  BEGIN PERFORM pulsefit.book_class(900001, 900003); RAISE EXCEPTION 'overbooked';
  EXCEPTION WHEN SQLSTATE 'PF001' THEN NULL; END;
  RAISE NOTICE 'PASS a full class refuses the third member (PF001)';

  PERFORM set_config('request.jwt.claims', u2, true);
  BEGIN PERFORM pulsefit.book_class(900002, 900002); RAISE EXCEPTION 'pack went below zero';
  EXCEPTION WHEN SQLSTATE 'PF002' THEN NULL; END;
  SELECT booked_count INTO bc FROM pulsefit.class_session WHERE class_session_id = 900002; ASSERT bc = 0, 'count after empty pack: ' || bc;
  RAISE NOTICE 'PASS an empty pack is refused (PF002) and the class counter is rolled back to 0';

  PERFORM set_config('request.jwt.claims', u1, true);
  BEGIN PERFORM pulsefit.cancel_booking(b2); RAISE EXCEPTION 'cancelled another member''s booking';
  EXCEPTION WHEN SQLSTATE 'PF006' THEN NULL; END;
  RAISE NOTICE 'PASS a member cannot cancel another member''s booking (PF006)';

  PERFORM set_config('request.jwt.claims', u2, true);
  PERFORM pulsefit.cancel_booking(b2);
  SELECT classes_left INTO left_ FROM pulsefit.membership WHERE membership_id = 900002; ASSERT left_ = 1, 'pack after cancel: ' || left_;
  SELECT booked_count INTO bc FROM pulsefit.class_session WHERE class_session_id = 900001; ASSERT bc = 1, 'count after cancel: ' || bc;
  BEGIN PERFORM pulsefit.cancel_booking(b2); RAISE EXCEPTION 'cancelled twice';
  EXCEPTION WHEN SQLSTATE 'PF006' THEN NULL; END;
  SELECT classes_left INTO left_ FROM pulsefit.membership WHERE membership_id = 900002; ASSERT left_ = 1, 'pack after second cancel: ' || left_;
  RAISE NOTICE 'PASS cancel gives the class back to the pack and the place to the class, once only';

  PERFORM set_config('request.jwt.claims', u3, true);
  b3 := pulsefit.book_class(900001, 900003);
  PERFORM pulsefit.cancel_booking(b3);
  PERFORM set_config('request.jwt.claims', u2, true);
  b2b := pulsefit.book_class(900001, 900002);
  ASSERT b2b = b2, 'rebooking should reuse the old row';
  SELECT classes_left INTO left_ FROM pulsefit.membership WHERE membership_id = 900002; ASSERT left_ = 0, 'pack after rebooking: ' || left_;
  RAISE NOTICE 'PASS booking again after cancelling reuses the same booking row and uses the pack again';

  RESET ROLE;   -- count as the owner: a member only sees their own bookings
  SELECT booked_count INTO bc FROM pulsefit.class_session WHERE class_session_id = 900001;
  SELECT count(*) INTO real FROM pulsefit.booking WHERE class_session_id = 900001 AND status IN ('booked', 'attended', 'no_show');
  ASSERT bc = real, 'counter ' || bc || ' differs from real bookings ' || real;
  RAISE NOTICE 'PASS booked_count (%) equals the real bookings (%)', bc, real;
END $$;
ROLLBACK;

\echo 'ALL RLS CHECKS PASSED'
