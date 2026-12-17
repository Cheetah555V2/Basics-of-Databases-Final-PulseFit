-- 20 five-minute classes tomorrow from 00:00 (trainer 2, distinct start times) and member 100's pack set to 1 class left
DROP TABLE IF EXISTS pack_sessions;
DELETE FROM pulsefit.booking WHERE class_session_id IN (SELECT class_session_id FROM pulsefit.class_session WHERE trainer_id = 2 AND capacity = 25
  AND (starts_at AT TIME ZONE 'Asia/Dubai')::time < time '02:00');
DELETE FROM pulsefit.class_session WHERE trainer_id = 2 AND capacity = 25 AND (starts_at AT TIME ZONE 'Asia/Dubai')::time < time '02:00';
CREATE TABLE pack_sessions AS
WITH c AS (
  INSERT INTO pulsefit.class_session (location_id, class_type_id, trainer_id, starts_at, ends_at, capacity)
  SELECT 1, 1, 2, (((now() AT TIME ZONE 'Asia/Dubai')::date + 1) + time '00:00' + g * interval '5 minutes') AT TIME ZONE 'Asia/Dubai',
                  (((now() AT TIME ZONE 'Asia/Dubai')::date + 1) + time '00:00' + g * interval '5 minutes' + interval '4 minutes') AT TIME ZONE 'Asia/Dubai', 25
  FROM generate_series(0, 19) g RETURNING class_session_id)
SELECT row_number() OVER (ORDER BY class_session_id) - 1 AS k, class_session_id FROM c;
GRANT SELECT ON pack_sessions TO authenticated;
UPDATE pulsefit.membership SET classes_left = 1 WHERE membership_id = (SELECT membership_id FROM race_map WHERE member_id = 100);
