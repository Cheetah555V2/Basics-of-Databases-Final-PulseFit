-- Add pay_at to pulsefit.membership (about 1M rows).
-- Nullable, no default: Postgres only changes the catalog, so no table rewrite
-- and the ACCESS EXCLUSIVE lock is held for milliseconds.
BEGIN;

-- Fail fast instead of queueing behind a long query and blocking all traffic.
SET LOCAL lock_timeout = '3s';

ALTER TABLE pulsefit.membership
  ADD COLUMN IF NOT EXISTS pay_at timestamptz;

COMMENT ON COLUMN pulsefit.membership.pay_at IS 'When the membership was paid. NULL for rows created before this column existed';

COMMIT;
