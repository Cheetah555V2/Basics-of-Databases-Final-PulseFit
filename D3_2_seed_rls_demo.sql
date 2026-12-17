-- =====================================================================
-- D3_2_seed_rls_demo.sql: demo logins for the row level security (D2_3_rls.sql).
-- Run after D3_1_seed.sql. Safe to run twice.
--
-- The uuids below are made up so that tests/rls works on any database.
-- On Supabase, create the users in Authentication, then replace each uuid
-- with that user's id (the same uuid must be used in the test login).
-- =====================================================================
BEGIN;

-- Three members that have bookings and door check-ins, so the demo has something to show.
WITH pick AS (
  SELECT m.member_id, row_number() OVER (ORDER BY m.member_id) AS rn
    FROM pulsefit.member m
   WHERE EXISTS (SELECT 1 FROM pulsefit.booking b WHERE b.member_id = m.member_id)
     AND EXISTS (SELECT 1 FROM pulsefit.card c JOIN pulsefit.check_in ci ON ci.card_id = c.card_id WHERE c.member_id = m.member_id)
   ORDER BY m.member_id
   LIMIT 3
)
UPDATE pulsefit.member m
   SET auth_user_id = ('a0000000-0000-0000-0000-0000000000a' || pick.rn)::uuid
  FROM pick
 WHERE m.member_id = pick.member_id;
UPDATE pulsefit.trainer SET auth_user_id = 'a0000000-0000-0000-0000-0000000000b1' WHERE trainer_id = 1;
UPDATE pulsefit.trainer SET auth_user_id = 'a0000000-0000-0000-0000-0000000000b2' WHERE trainer_id = 2;

INSERT INTO pulsefit.staff (auth_user_id, full_name, role, location_id) VALUES
  ('a0000000-0000-0000-0000-0000000000c1', 'Demo front desk, location 1',    'front_desk',       1),
  ('a0000000-0000-0000-0000-0000000000c2', 'Demo location manager, location 1', 'location_manager', 1),
  ('a0000000-0000-0000-0000-0000000000c3', 'Demo location manager, location 2', 'location_manager', 2),
  ('a0000000-0000-0000-0000-0000000000c4', 'Demo head office',               'head_office',      NULL)
ON CONFLICT (auth_user_id) DO NOTHING;

COMMIT;
