-- after a run: bookings made, counter, capacity, packs below zero, counter check (all must be as stated)
SELECT (SELECT count(*) FROM pulsefit.booking WHERE class_session_id = (SELECT id FROM race_session) AND status = 'booked') AS bookings,
       (SELECT booked_count FROM pulsefit.class_session WHERE class_session_id = (SELECT id FROM race_session)) AS booked_count,
       (SELECT capacity FROM pulsefit.class_session WHERE class_session_id = (SELECT id FROM race_session)) AS capacity,
       (SELECT count(*) FROM pulsefit.membership WHERE classes_left < 0) AS packs_below_zero,
       (SELECT count(*) FROM pulsefit.booking b JOIN race_map r ON r.membership_id = b.membership_id AND r.is_pack
          WHERE b.class_session_id = (SELECT id FROM race_session)) AS pack_bookings,
       (SELECT sum((SELECT class_count FROM pulsefit.membership_plan p WHERE p.plan_id = m.plan_id) - m.classes_left)
          FROM pulsefit.membership m JOIN race_map r USING (membership_id) WHERE r.is_pack) AS pack_classes_used;
