-- perf/D3_4_scale_check_in.sql : grow check_in to about 11 million rows (one year at 30,000 a day, D1 5.1)
-- Run on a TEST COPY after D2_1_schema.sql + D3_1_seed.sql. It first drops the two secondary indexes, so
-- the "before" plans have none; 02_after.sql builds them again. Takes a few minutes.
\timing on
DROP INDEX IF EXISTS pulsefit.check_in_swiped_at_idx;
DROP INDEX IF EXISTS pulsefit.check_in_card_id_swiped_at_idx;
SELECT setseed(0.7);

-- D1 assumes about 100,000 valid members. The seed has 2,000, which would put 5,000 swipes on every
-- card, so add members and cards up to 100,000 (test copy only; ids above 2,000 are marked by '+9715500').
INSERT INTO pulsefit.member (full_name, phone, email)
SELECT 'Load test ' || n, '+9715500' || lpad(n::text, 6, '0'), 'load' || n || '@example.test'
FROM generate_series(1, 98000) n;
INSERT INTO pulsefit.card (member_id, card_number)
SELECT m.member_id, 'LOAD-' || m.member_id FROM pulsefit.member m WHERE m.phone LIKE '+9715500%';
ANALYZE pulsefit.member; ANALYZE pulsefit.card;

CREATE TEMP TABLE hr AS            -- 100 slots; hours repeated by weight, so peaks at 06-08 and 17-20
WITH w(h, n) AS (VALUES (5,2),(6,9),(7,11),(8,6),(9,4),(10,3),(11,3),(12,5),(13,4),(14,3),(15,3),(16,5),
                        (17,9),(18,11),(19,9),(20,5),(21,3),(22,2),(23,1),(4,1))
SELECT array_agg(h ORDER BY h) AS slots FROM w, LATERAL generate_series(1, n);

WITH cfg AS (SELECT (now() AT TIME ZONE 'Asia/Dubai')::date AS today, 365 AS days, 30000 AS per_day),
cards AS (SELECT array_agg(card_id) AS ids FROM pulsefit.card)
INSERT INTO pulsefit.check_in (card_id, location_id, swiped_at, result, reader_event_id)
SELECT ids[1 + floor(random() * cardinality(ids))::int],
       1 + floor(random() * 8)::int,
       ((cfg.today - cfg.days + g / cfg.per_day)::timestamp
          + make_interval(hours => slots[1 + (floor(((g % cfg.per_day)::numeric / cfg.per_day) * cardinality(slots)))::int],
                          mins => floor(random() * 60)::int, secs => floor(random() * 60)::int)) AT TIME ZONE 'Asia/Dubai',
       CASE WHEN random() < 0.04 THEN 'denied' ELSE 'allowed' END,
       gen_random_uuid()
FROM cfg, cards, hr, generate_series(0, 365 * 30000 - 1) g;

ANALYZE pulsefit.check_in;
SELECT count(*) AS rows, min(swiped_at) AS first, max(swiped_at) AS last,
       pg_size_pretty(pg_total_relation_size('pulsefit.check_in')) AS size_with_pk_and_unique
FROM pulsefit.check_in;
