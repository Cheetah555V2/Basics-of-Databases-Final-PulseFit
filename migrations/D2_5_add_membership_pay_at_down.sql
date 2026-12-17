BEGIN;
SET LOCAL lock_timeout = '3s';
ALTER TABLE pulsefit.membership DROP COLUMN IF EXISTS pay_at;
COMMIT;
