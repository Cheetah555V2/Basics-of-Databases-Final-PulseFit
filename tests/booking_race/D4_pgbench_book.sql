-- pgbench script: client k is member k+1 and books the race class once, as a logged-in member (role authenticated)
\set k :client_id
SELECT member_id AS mid, membership_id AS ms, (SELECT id FROM race_session) AS sess FROM race_map WHERE k = :k \gset
BEGIN;
SELECT set_config('request.jwt.claims', json_build_object('sub', auth_user_id)::text, true) FROM pulsefit.member WHERE member_id = :mid;
SET LOCAL ROLE authenticated;
SELECT race_try(:sess, :ms);
COMMIT;
