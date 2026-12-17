-- =====================================================================
-- D2_3_rls.sql: who may see and change what (row level security) for PulseFit.
--
-- Run AFTER D2_1_schema.sql, on Supabase (it uses auth.uid() and the roles
-- anon and authenticated). To try it on a plain PostgreSQL, run
-- tests/rls/D2_2_auth_stub.sql first. Safe to run again.
--
-- The idea
--   * Every logged-in person (member, trainer, staff) is the same database
--     role: authenticated. So WHAT they may see is decided by policies that
--     look up who auth.uid() is, not by table privileges.
--   * A policy limits rows. It cannot hide a column, so a view does that
--     (v_trainer_roster, v_trainer_name).
--   * A booking changes a class counter and a pack, which members may not
--     update directly. So booking and cancelling go through two functions
--     (book_class, cancel_booking) that run as the table owner.
--   * The door reader and the nightly DuckDB job are not people. They get
--     their own roles with the smallest rights that work.
--   * RLS is not FORCEd: the table owner (postgres) skips it. The helper
--     functions and the seed need that.
--   * The schema pulsefit is NOT exposed in the Supabase API settings.
--     If you expose it, check the Supabase security advisor first: the
--     views and functions below run with the owner's rights on purpose.
-- =====================================================================

BEGIN;

-- 1. Roles for the two systems. Give them a login and password outside
--    this file (ALTER ROLE ... LOGIN PASSWORD ...); never put a password here.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'door_reader') THEN
    CREATE ROLE door_reader NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'analytics_job') THEN
    CREATE ROLE analytics_job NOLOGIN;
  END IF;
END $$;

-- 2. Start clean so the file can run twice: drop every policy of the schema.
DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT schemaname, tablename, policyname FROM pg_policies WHERE schemaname = 'pulsefit' LOOP
    EXECUTE format('DROP POLICY %I ON %I.%I', r.policyname, r.schemaname, r.tablename);
  END LOOP;
END $$;

-- 3. Who is calling? These read the login (auth.uid()) and look it up.
--    SECURITY DEFINER so that looking up member or staff does not run into
--    the policies of those same tables.
CREATE OR REPLACE FUNCTION pulsefit.my_member_id() RETURNS int
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pulsefit, pg_temp AS
$$ SELECT member_id FROM pulsefit.member WHERE auth_user_id = (SELECT auth.uid()) $$;

CREATE OR REPLACE FUNCTION pulsefit.my_trainer_id() RETURNS int
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pulsefit, pg_temp AS
$$ SELECT trainer_id FROM pulsefit.trainer WHERE auth_user_id = (SELECT auth.uid()) $$;

CREATE OR REPLACE FUNCTION pulsefit.my_staff_role() RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pulsefit, pg_temp AS
$$ SELECT role FROM pulsefit.staff WHERE auth_user_id = (SELECT auth.uid()) $$;

CREATE OR REPLACE FUNCTION pulsefit.my_staff_location() RETURNS int
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pulsefit, pg_temp AS
$$ SELECT location_id FROM pulsefit.staff WHERE auth_user_id = (SELECT auth.uid()) $$;

-- The two triggers of D2_1_schema.sql lock the plan row (FOR SHARE) and read
-- membership. Front desk has no right to do that, so they run as the owner.
ALTER FUNCTION pulsefit.check_classes_left()  SECURITY DEFINER SET search_path = pulsefit, pg_temp;
ALTER FUNCTION pulsefit.keep_sold_plan_type() SECURITY DEFINER SET search_path = pulsefit, pg_temp;

-- 4. Views that show some columns (policies cannot hide columns).
--    They run with the owner's rights, so each one filters by who is asking.
CREATE OR REPLACE VIEW pulsefit.v_trainer_name WITH (security_barrier = true) AS
SELECT trainer_id, full_name FROM pulsefit.trainer;

-- A trainer's roster: names of the members booked in their own classes. No phone, no email.
CREATE OR REPLACE VIEW pulsefit.v_trainer_roster WITH (security_barrier = true) AS
SELECT b.class_session_id, b.booking_id, b.member_id, m.full_name AS member_name, b.status
  FROM pulsefit.booking b
  JOIN pulsefit.class_session s ON s.class_session_id = b.class_session_id
  JOIN pulsefit.member m        ON m.member_id = b.member_id
 WHERE s.trainer_id = (SELECT pulsefit.my_trainer_id())
   AND b.status <> 'cancelled';

-- 5. Booking and cancelling: the safe write of ADR-2, as functions.
--    Same order as ADR-2: the class row, then the pack, then the booking row.
--    An error rolls back the whole call, so a failed call changes nothing.
--    Error codes: PF001 class full or started, PF002 no classes left,
--    PF003 already booked, PF004 membership not valid for this member and day,
--    PF005 not a member, PF006 no such active booking, PF007 class started.
CREATE OR REPLACE FUNCTION pulsefit.book_class(p_class_session_id int, p_membership_id int)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path = pulsefit, pg_temp AS $$
DECLARE
  v_member     int := pulsefit.my_member_id();
  v_class_day  date;
  v_plan_type  text;
  v_booking_id bigint;
BEGIN
  IF v_member IS NULL THEN
    RAISE EXCEPTION 'only a member can book a class' USING ERRCODE = 'PF005';
  END IF;

  -- 1. The place. The rule is inside the statement.
  UPDATE class_session SET booked_count = booked_count + 1
   WHERE class_session_id = p_class_session_id AND booked_count < capacity AND starts_at > now()
  RETURNING (starts_at AT TIME ZONE 'Asia/Dubai')::date INTO v_class_day;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'the class is full, has started or does not exist' USING ERRCODE = 'PF001';
  END IF;

  -- 2. The membership: this member's own, valid on the class day.
  SELECT p.plan_type INTO v_plan_type
    FROM membership m JOIN membership_plan p ON p.plan_id = m.plan_id
   WHERE m.membership_id = p_membership_id AND m.member_id = v_member
     AND m.starts_on <= v_class_day AND m.ends_on >= v_class_day;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'this membership is not valid for you on the class day' USING ERRCODE = 'PF004';
  END IF;
  IF v_plan_type = 'class_pack' THEN
    UPDATE membership SET classes_left = classes_left - 1
     WHERE membership_id = p_membership_id AND classes_left > 0;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'no classes left in the pack' USING ERRCODE = 'PF002';
    END IF;
  END IF;

  -- 3. The booking row. A cancelled row of the same member and class is reused.
  INSERT INTO booking (class_session_id, member_id, membership_id)
  VALUES (p_class_session_id, v_member, p_membership_id)
  ON CONFLICT (class_session_id, member_id) DO UPDATE
     SET status = 'booked', booked_at = now(), cancelled_at = NULL, membership_id = EXCLUDED.membership_id
   WHERE booking.status = 'cancelled'
  RETURNING booking_id INTO v_booking_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'you already have a booking for this class' USING ERRCODE = 'PF003';
  END IF;

  RETURN v_booking_id;
END $$;

CREATE OR REPLACE FUNCTION pulsefit.cancel_booking(p_booking_id bigint)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pulsefit, pg_temp AS $$
DECLARE
  v_member     int := pulsefit.my_member_id();
  v_session    int;
  v_membership int;
BEGIN
  IF v_member IS NULL THEN
    RAISE EXCEPTION 'only a member can cancel a booking' USING ERRCODE = 'PF005';
  END IF;

  SELECT class_session_id INTO v_session FROM booking WHERE booking_id = p_booking_id AND member_id = v_member;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'no such booking' USING ERRCODE = 'PF006';
  END IF;

  -- Lock the class row first (same order as book_class). Only before the class starts.
  PERFORM 1 FROM class_session WHERE class_session_id = v_session AND starts_at > now() FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'the class has started, so the booking cannot be cancelled' USING ERRCODE = 'PF007';
  END IF;

  UPDATE booking SET status = 'cancelled', cancelled_at = now()
   WHERE booking_id = p_booking_id AND member_id = v_member AND status = 'booked'
  RETURNING membership_id INTO v_membership;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'this booking is not active' USING ERRCODE = 'PF006';
  END IF;

  UPDATE class_session SET booked_count = booked_count - 1 WHERE class_session_id = v_session;

  -- The class goes back to a pack (not to a monthly or yearly membership).
  UPDATE membership SET classes_left = classes_left + 1
    FROM membership_plan p
   WHERE membership.membership_id = v_membership AND p.plan_id = membership.plan_id AND p.plan_type = 'class_pack';
END $$;

-- The door reader has NO table rights. It uses two functions only (D1 3.3, 3.7):
--   door_check(card_number)  may this card enter now? Answers true or false, nothing else.
--   record_swipe(...)        stores the swipe.
-- The reader never sees a card id, a member id, a membership or a booking.
--
-- Rule: the card is active, and the member has a membership valid today that is
-- monthly or yearly, or a class pack with classes left or a booked class today.
-- A blocked card, an unknown card and an expired membership all answer false.
DROP FUNCTION IF EXISTS pulsefit.record_swipe(int, int, timestamptz, text, uuid);   -- the old signature

CREATE OR REPLACE FUNCTION pulsefit.door_check(p_card_number text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pulsefit, pg_temp AS $$
  WITH today AS (SELECT (now() AT TIME ZONE 'Asia/Dubai')::date AS d)
  SELECT EXISTS (
    SELECT 1
      FROM card c
      JOIN membership m       ON m.member_id = c.member_id
      JOIN membership_plan p  ON p.plan_id = m.plan_id, today
     WHERE c.card_number = p_card_number AND c.status = 'active'
       AND m.starts_on <= today.d AND m.ends_on >= today.d
       AND (   p.plan_type <> 'class_pack'
            OR m.classes_left > 0
            OR EXISTS (SELECT 1 FROM booking b JOIN class_session s ON s.class_session_id = b.class_session_id
                        WHERE b.member_id = c.member_id AND b.status IN ('booked', 'attended')
                          AND (s.starts_at AT TIME ZONE 'Asia/Dubai')::date = today.d))
  )
$$;

-- A swipe sent again (same reader_event_id) is stored once: true = stored, false = already stored.
-- NULL = no such card, so nothing could be stored (check_in needs a card).
-- The reader says the result because a reader that was offline sends swipes days later,
-- after staff let the member in by hand.
CREATE OR REPLACE FUNCTION pulsefit.record_swipe(p_card_number text, p_location_id int, p_swiped_at timestamptz,
                                                 p_result text, p_reader_event_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = pulsefit, pg_temp AS $$
DECLARE v_card int;
BEGIN
  SELECT card_id INTO v_card FROM card WHERE card_number = p_card_number;
  IF v_card IS NULL THEN
    RETURN NULL;
  END IF;
  INSERT INTO check_in (card_id, location_id, swiped_at, result, reader_event_id)
  VALUES (v_card, p_location_id, p_swiped_at, p_result, p_reader_event_id)
  ON CONFLICT (reader_event_id) DO NOTHING;
  RETURN FOUND;
END $$;

-- 6. Rights on tables, columns and functions. Start from nothing, then add.
REVOKE ALL ON SCHEMA pulsefit FROM PUBLIC, anon;
REVOKE ALL ON ALL TABLES    IN SCHEMA pulsefit FROM PUBLIC, anon, authenticated, door_reader, analytics_job;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA pulsefit FROM PUBLIC, anon, authenticated, door_reader, analytics_job;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA pulsefit FROM PUBLIC, anon, authenticated, door_reader, analytics_job;
ALTER DEFAULT PRIVILEGES IN SCHEMA pulsefit REVOKE ALL ON TABLES FROM anon, authenticated;

GRANT USAGE ON SCHEMA pulsefit TO authenticated, door_reader, analytics_job;

-- Logged-in people: columns that a policy then limits by row.
GRANT SELECT ON pulsefit.location, pulsefit.class_type, pulsefit.membership_plan, pulsefit.member,
                pulsefit.card, pulsefit.membership, pulsefit.trainer, pulsefit.class_session,
                pulsefit.booking, pulsefit.check_in, pulsefit.staff,
                pulsefit.v_trainer_name, pulsefit.v_trainer_roster
  TO authenticated;
GRANT INSERT, UPDATE, DELETE ON pulsefit.location, pulsefit.class_type, pulsefit.membership_plan, pulsefit.staff TO authenticated;
GRANT INSERT (full_name, phone, email, auth_user_id), UPDATE (full_name, phone, email, auth_user_id) ON pulsefit.member TO authenticated;
GRANT INSERT (member_id, card_number, status), UPDATE (status) ON pulsefit.card TO authenticated;
GRANT INSERT (member_id, plan_id, price_paid, currency_code, starts_on, ends_on, classes_left) ON pulsefit.membership TO authenticated;
GRANT INSERT (location_id, class_type_id, trainer_id, starts_at, ends_at, capacity),
      UPDATE (class_type_id, trainer_id, starts_at, ends_at, capacity), DELETE ON pulsefit.class_session TO authenticated;
GRANT UPDATE (status, marked_at) ON pulsefit.booking TO authenticated;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA pulsefit TO authenticated;
GRANT EXECUTE ON FUNCTION pulsefit.my_member_id(), pulsefit.my_trainer_id(), pulsefit.my_staff_role(),
                          pulsefit.my_staff_location(), pulsefit.book_class(int, int), pulsefit.cancel_booking(bigint)
  TO authenticated;

-- Door reader: no table, column or row rights at all. Two functions, nothing else.
GRANT EXECUTE ON FUNCTION pulsefit.door_check(text), pulsefit.record_swipe(text, int, timestamptz, text, uuid) TO door_reader;

-- Nightly DuckDB job (ADR-1, D1 5.3): it reads one view and has no right on check_in, card or member.
-- person_key is an HMAC of member_id, so a card replaced mid-week keeps the same key, and the job
-- never sees card_id, a name or a phone number. The key is NOT in the database: the job sets it for
-- its session (SET pulsefit.person_key = '...') from a secret kept outside the DuckDB file. If it is
-- not set, the view fails instead of returning rows. Plain hashing would not do: member ids are small
-- numbers, so anyone could try them all. Like the other views here, it runs with the owner's rights.
-- The DuckDB file itself is opened by head office only (a file permission, outside the database).
-- Not built: plan_id (counts per membership plan).
CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE OR REPLACE VIEW pulsefit.check_in_for_job AS
SELECT c.check_in_id, c.location_id, c.swiped_at, c.result, c.reader_event_id,
       encode(hmac(k.member_id::text, current_setting('pulsefit.person_key'), 'sha256'), 'hex') AS person_key
FROM pulsefit.check_in c
JOIN pulsefit.card k ON k.card_id = c.card_id;
GRANT SELECT ON pulsefit.check_in_for_job TO analytics_job;
GRANT SELECT (location_id, name) ON pulsefit.location TO analytics_job;

-- 7. Policies. my_*() are wrapped in (SELECT ...) so each is evaluated once per query.

ALTER TABLE pulsefit.location        ENABLE ROW LEVEL SECURITY;
ALTER TABLE pulsefit.class_type      ENABLE ROW LEVEL SECURITY;
ALTER TABLE pulsefit.membership_plan ENABLE ROW LEVEL SECURITY;
ALTER TABLE pulsefit.member          ENABLE ROW LEVEL SECURITY;
ALTER TABLE pulsefit.card            ENABLE ROW LEVEL SECURITY;
ALTER TABLE pulsefit.membership      ENABLE ROW LEVEL SECURITY;
ALTER TABLE pulsefit.trainer         ENABLE ROW LEVEL SECURITY;
ALTER TABLE pulsefit.class_session   ENABLE ROW LEVEL SECURITY;
ALTER TABLE pulsefit.booking         ENABLE ROW LEVEL SECURITY;
ALTER TABLE pulsefit.check_in        ENABLE ROW LEVEL SECURITY;
ALTER TABLE pulsefit.staff           ENABLE ROW LEVEL SECURITY;

-- Reference data: everyone logged in reads it; head office changes it (D1: sets plans and prices).
CREATE POLICY location_read ON pulsefit.location FOR SELECT TO authenticated, analytics_job USING (true);
CREATE POLICY location_head_office ON pulsefit.location FOR ALL TO authenticated
  USING ((SELECT pulsefit.my_staff_role()) = 'head_office') WITH CHECK ((SELECT pulsefit.my_staff_role()) = 'head_office');

CREATE POLICY class_type_read ON pulsefit.class_type FOR SELECT TO authenticated USING (true);
CREATE POLICY class_type_head_office ON pulsefit.class_type FOR ALL TO authenticated
  USING ((SELECT pulsefit.my_staff_role()) = 'head_office') WITH CHECK ((SELECT pulsefit.my_staff_role()) = 'head_office');

CREATE POLICY plan_read ON pulsefit.membership_plan FOR SELECT TO authenticated USING (true);
CREATE POLICY plan_head_office ON pulsefit.membership_plan FOR ALL TO authenticated
  USING ((SELECT pulsefit.my_staff_role()) = 'head_office') WITH CHECK ((SELECT pulsefit.my_staff_role()) = 'head_office');

-- Contact details (member, trainer): the person, front desk and location managers. Not head office, not other members.
CREATE POLICY member_read ON pulsefit.member FOR SELECT TO authenticated
  USING (member_id = (SELECT pulsefit.my_member_id())
         OR (SELECT pulsefit.my_staff_role()) IN ('front_desk', 'location_manager'));
CREATE POLICY member_insert ON pulsefit.member FOR INSERT TO authenticated
  WITH CHECK ((SELECT pulsefit.my_staff_role()) = 'front_desk');
CREATE POLICY member_update ON pulsefit.member FOR UPDATE TO authenticated
  USING ((SELECT pulsefit.my_staff_role()) = 'front_desk') WITH CHECK ((SELECT pulsefit.my_staff_role()) = 'front_desk');

CREATE POLICY trainer_read ON pulsefit.trainer FOR SELECT TO authenticated
  USING (trainer_id = (SELECT pulsefit.my_trainer_id())
         OR (SELECT pulsefit.my_staff_role()) IN ('front_desk', 'location_manager'));

-- Cards: front desk issues and blocks them.
CREATE POLICY card_read ON pulsefit.card FOR SELECT TO authenticated
  USING (member_id = (SELECT pulsefit.my_member_id())
         OR (SELECT pulsefit.my_staff_role()) IN ('front_desk', 'location_manager'));
CREATE POLICY card_insert ON pulsefit.card FOR INSERT TO authenticated
  WITH CHECK ((SELECT pulsefit.my_staff_role()) = 'front_desk');
CREATE POLICY card_update ON pulsefit.card FOR UPDATE TO authenticated
  USING ((SELECT pulsefit.my_staff_role()) = 'front_desk') WITH CHECK ((SELECT pulsefit.my_staff_role()) = 'front_desk');

-- Memberships: the member's own; staff and head office (churn, expiry) see all. Front desk sells them.
CREATE POLICY membership_read ON pulsefit.membership FOR SELECT TO authenticated
  USING (member_id = (SELECT pulsefit.my_member_id())
         OR (SELECT pulsefit.my_staff_role()) IN ('front_desk', 'location_manager', 'head_office'));
CREATE POLICY membership_insert ON pulsefit.membership FOR INSERT TO authenticated
  WITH CHECK ((SELECT pulsefit.my_staff_role()) = 'front_desk');

-- Staff: your own row; head office manages all.
CREATE POLICY staff_read_own ON pulsefit.staff FOR SELECT TO authenticated USING (auth_user_id = (SELECT auth.uid()));
CREATE POLICY staff_head_office ON pulsefit.staff FOR ALL TO authenticated
  USING ((SELECT pulsefit.my_staff_role()) = 'head_office') WITH CHECK ((SELECT pulsefit.my_staff_role()) = 'head_office');

-- Classes: everyone logged in sees the timetable; a location manager changes their own gym's.
CREATE POLICY session_read ON pulsefit.class_session FOR SELECT TO authenticated USING (true);
CREATE POLICY session_insert ON pulsefit.class_session FOR INSERT TO authenticated
  WITH CHECK ((SELECT pulsefit.my_staff_role()) = 'location_manager' AND location_id = (SELECT pulsefit.my_staff_location()));
CREATE POLICY session_update ON pulsefit.class_session FOR UPDATE TO authenticated
  USING ((SELECT pulsefit.my_staff_role()) = 'location_manager' AND location_id = (SELECT pulsefit.my_staff_location()))
  WITH CHECK ((SELECT pulsefit.my_staff_role()) = 'location_manager' AND location_id = (SELECT pulsefit.my_staff_location()));
CREATE POLICY session_delete ON pulsefit.class_session FOR DELETE TO authenticated
  USING ((SELECT pulsefit.my_staff_role()) = 'location_manager' AND location_id = (SELECT pulsefit.my_staff_location()));

-- Bookings: the member's own; the trainer of the class; staff of the class's gym; head office all.
-- Nobody inserts or deletes directly (book_class and cancel_booking do). A trainer marks attendance.
CREATE POLICY booking_read ON pulsefit.booking FOR SELECT TO authenticated
  USING (member_id = (SELECT pulsefit.my_member_id())
         OR (SELECT pulsefit.my_staff_role()) = 'head_office'
         OR EXISTS (SELECT 1 FROM pulsefit.class_session s
                     WHERE s.class_session_id = booking.class_session_id
                       AND (s.trainer_id = (SELECT pulsefit.my_trainer_id())
                            OR ((SELECT pulsefit.my_staff_role()) IN ('front_desk', 'location_manager')
                                AND s.location_id = (SELECT pulsefit.my_staff_location())))));
CREATE POLICY booking_mark ON pulsefit.booking FOR UPDATE TO authenticated
  USING (status <> 'cancelled'
         AND EXISTS (SELECT 1 FROM pulsefit.class_session s
                      WHERE s.class_session_id = booking.class_session_id AND s.trainer_id = (SELECT pulsefit.my_trainer_id())))
  WITH CHECK (status IN ('attended', 'no_show'));

-- Check-ins: the member's own; staff of that gym; head office all. The reader writes (record_swipe); the job reads the view check_in_for_job.
CREATE POLICY checkin_read ON pulsefit.check_in FOR SELECT TO authenticated
  USING (card_id IN (SELECT card_id FROM pulsefit.card WHERE member_id = (SELECT pulsefit.my_member_id()))
         OR (SELECT pulsefit.my_staff_role()) = 'head_office'
         OR ((SELECT pulsefit.my_staff_role()) IN ('front_desk', 'location_manager')
             AND location_id = (SELECT pulsefit.my_staff_location())));

COMMIT;
