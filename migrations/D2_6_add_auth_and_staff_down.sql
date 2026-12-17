-- Run the policies off first: D2_3_rls.sql depends on these columns and on staff.
-- (DROP TABLE and DROP COLUMN fail while a policy, view or function uses them.)
BEGIN;
SET LOCAL lock_timeout = '3s';
DROP TABLE IF EXISTS pulsefit.staff;
ALTER TABLE pulsefit.member  DROP COLUMN IF EXISTS auth_user_id;
ALTER TABLE pulsefit.trainer DROP COLUMN IF EXISTS auth_user_id;
COMMIT;
