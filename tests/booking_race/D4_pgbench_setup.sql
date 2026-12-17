-- D4 race test with pgbench. TEST COPY ONLY: gives 100 members a login and a membership, and adds one class.
-- Run after D2_1_schema.sql, D3_1_seed.sql, tests/rls/D2_2_auth_stub.sql (plain PostgreSQL only) and D2_3_rls.sql.
DROP TABLE IF EXISTS race_map, race_session, race_log;
UPDATE pulsefit.member SET auth_user_id = md5('pf-member-' || member_id)::uuid WHERE auth_user_id IS NULL;

-- run again safely: remove an earlier race class and the memberships this script made for members 1..100
DELETE FROM pulsefit.booking WHERE class_session_id IN (SELECT class_session_id FROM pulsefit.class_session WHERE trainer_id = 1 AND capacity = 30
  AND starts_at = (((now() AT TIME ZONE 'Asia/Dubai')::date + 1) + time '03:00') AT TIME ZONE 'Asia/Dubai');
DELETE FROM pulsefit.class_session WHERE trainer_id = 1 AND capacity = 30
  AND starts_at = (((now() AT TIME ZONE 'Asia/Dubai')::date + 1) + time '03:00') AT TIME ZONE 'Asia/Dubai';

-- a 30-place class tomorrow at 03:00 Dubai, 5 minutes long (the seed has no class at that hour)
CREATE TABLE race_session AS
WITH c AS (
  INSERT INTO pulsefit.class_session (location_id, class_type_id, trainer_id, starts_at, ends_at, capacity)
  SELECT 1, 1, 1, (((now() AT TIME ZONE 'Asia/Dubai')::date + 1) + time '03:00') AT TIME ZONE 'Asia/Dubai',
                  (((now() AT TIME ZONE 'Asia/Dubai')::date + 1) + time '03:05') AT TIME ZONE 'Asia/Dubai', 30
  RETURNING class_session_id)
SELECT class_session_id AS id FROM c;

-- members 1..60 get a monthly membership, 61..100 a class pack with its full class_count
CREATE TABLE race_map (k int PRIMARY KEY, member_id int, membership_id int, is_pack boolean);
WITH today AS (SELECT (now() AT TIME ZONE 'Asia/Dubai')::date AS d),
mp AS (SELECT (SELECT plan_id FROM pulsefit.membership_plan WHERE plan_type = 'monthly' LIMIT 1) AS monthly,
              (SELECT plan_id FROM pulsefit.membership_plan WHERE plan_type = 'class_pack' ORDER BY class_count LIMIT 1) AS pack),
ins AS (
  INSERT INTO pulsefit.membership (member_id, plan_id, price_paid, starts_on, ends_on, classes_left)
  SELECT g, CASE WHEN g <= 60 THEN mp.monthly ELSE mp.pack END, 1,
         today.d, today.d + 30,
         CASE WHEN g <= 60 THEN NULL ELSE (SELECT class_count FROM pulsefit.membership_plan WHERE plan_id = mp.pack) END
  FROM generate_series(1, 100) g, today, mp
  RETURNING membership_id, member_id, classes_left)
INSERT INTO race_map SELECT member_id - 1, member_id, membership_id, classes_left IS NOT NULL FROM ins;

-- reset between runs: no booking for the race class, counter 0, packs full again
CREATE OR REPLACE FUNCTION race_reset() RETURNS void LANGUAGE sql AS $$
  DELETE FROM pulsefit.booking WHERE class_session_id = (SELECT id FROM race_session);
  UPDATE pulsefit.class_session SET booked_count = 0 WHERE class_session_id = (SELECT id FROM race_session);
  UPDATE pulsefit.membership m SET classes_left = (SELECT p.class_count FROM pulsefit.membership_plan p WHERE p.plan_id = m.plan_id)
   WHERE m.membership_id IN (SELECT membership_id FROM race_map WHERE is_pack);
$$;

-- pgbench 17 stops a client at its first error, so a refused booking is caught here and logged by its code:
-- ok, PF001 (class full), PF002 (no classes left), PF003 (already booked), ...
CREATE TABLE race_log (code text NOT NULL, at timestamptz NOT NULL DEFAULT clock_timestamp());
GRANT INSERT ON race_log TO authenticated;
CREATE OR REPLACE FUNCTION race_try(p_sess int, p_ms int) RETURNS text LANGUAGE plpgsql AS $$
DECLARE v text := 'ok';
BEGIN
  BEGIN
    PERFORM pulsefit.book_class(p_sess, p_ms);
  EXCEPTION WHEN OTHERS THEN v := SQLSTATE;
  END;
  INSERT INTO race_log (code) VALUES (v);
  RETURN v;
END $$;
GRANT EXECUTE ON FUNCTION race_try(int, int) TO authenticated;
