-- pgbench script: client k tries to book class k with the SAME member's pack (member 100 has 1 class left)
\set k :client_id
SELECT (SELECT class_session_id FROM pack_sessions WHERE k = :k) AS sess, membership_id AS ms FROM race_map WHERE member_id = 100 \gset
BEGIN;
SELECT set_config('request.jwt.claims', json_build_object('sub', auth_user_id)::text, true) FROM pulsefit.member WHERE member_id = 100;
SET LOCAL ROLE authenticated;
SELECT race_try(:sess, :ms);
COMMIT;
