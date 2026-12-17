-- pgbench script: one door swipe, like record_swipe() stores it (allowed, new reader_event_id)
\set cid random(1, 2300)
\set loc random(1, 8)
INSERT INTO pulsefit.check_in (card_id, location_id, swiped_at, result, reader_event_id)
VALUES (:cid, :loc, now(), 'allowed', gen_random_uuid());
