-- Daily counter check for ADR-2: any row returned is an alert.
-- Lists every class where booked_count differs from the number of counted bookings, or is above capacity.
SELECT s.class_session_id, s.booked_count, s.capacity, count(b.*) AS real_bookings
FROM pulsefit.class_session s
LEFT JOIN pulsefit.booking b
  ON b.class_session_id = s.class_session_id AND b.status IN ('booked', 'attended', 'no_show')
GROUP BY s.class_session_id
HAVING s.booked_count <> count(b.*) OR s.booked_count > s.capacity;
