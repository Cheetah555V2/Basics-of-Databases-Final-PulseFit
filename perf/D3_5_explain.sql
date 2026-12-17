-- perf/D3_5_explain.sql : EXPLAIN (ANALYZE, BUFFERS) of the two most important queries.
-- Run it three times, once per stage (see D3_run_perf.sh): the stage only changes which indexes exist.
-- Q5 = peak check-in hours (D1 Q5; the weekly analytics and the biggest scan).
-- Q2 = a member's last 30 days (D1 Q2; the app screen, runs for 20% of members a day, must be under 500 ms).
SET max_parallel_workers_per_gather = 0;   -- one worker, so before/after compare the index, not the CPU count
SET jit = off;
\echo '===== Q5 (run 1, may be cold) ====='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
WITH p AS (SELECT now() AS as_of, 28 AS days),
hourly AS (
  SELECT ci.location_id, extract(hour FROM ci.swiped_at AT TIME ZONE 'Asia/Dubai')::int AS hour_of_day, count(*) AS check_ins
  FROM p JOIN pulsefit.check_in ci
    ON ci.swiped_at > p.as_of - p.days * interval '1 day' AND ci.swiped_at <= p.as_of AND ci.result = 'allowed'
  GROUP BY 1, 2),
ranked AS (SELECT h.*, row_number() OVER (PARTITION BY h.location_id ORDER BY h.check_ins DESC, h.hour_of_day) AS rnk FROM hourly h)
SELECT l.name, r.rnk, r.hour_of_day, r.check_ins, round(r.check_ins / 28.0, 1)
FROM ranked r JOIN pulsefit.location l USING (location_id) WHERE r.rnk <= 3 ORDER BY l.name, r.rnk;

\echo '===== Q5 (run 2, warm) ====='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
WITH p AS (SELECT now() AS as_of, 28 AS days),
hourly AS (
  SELECT ci.location_id, extract(hour FROM ci.swiped_at AT TIME ZONE 'Asia/Dubai')::int AS hour_of_day, count(*) AS check_ins
  FROM p JOIN pulsefit.check_in ci
    ON ci.swiped_at > p.as_of - p.days * interval '1 day' AND ci.swiped_at <= p.as_of AND ci.result = 'allowed'
  GROUP BY 1, 2),
ranked AS (SELECT h.*, row_number() OVER (PARTITION BY h.location_id ORDER BY h.check_ins DESC, h.hour_of_day) AS rnk FROM hourly h)
SELECT l.name, r.rnk, r.hour_of_day, r.check_ins, round(r.check_ins / 28.0, 1)
FROM ranked r JOIN pulsefit.location l USING (location_id) WHERE r.rnk <= 3 ORDER BY l.name, r.rnk;

\echo '===== Q2 member 5000 (run 1) ====='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
WITH p AS (SELECT 5000 AS member_id, now() AS as_of)
SELECT 'class', s.starts_at AT TIME ZONE 'Asia/Dubai', l.name, ct.name
FROM p JOIN pulsefit.booking b ON b.member_id = p.member_id AND b.status = 'attended'
JOIN pulsefit.class_session s ON s.class_session_id = b.class_session_id
JOIN pulsefit.location l ON l.location_id = s.location_id
JOIN pulsefit.class_type ct ON ct.class_type_id = s.class_type_id
WHERE s.starts_at >= p.as_of - interval '30 days' AND s.starts_at < p.as_of
UNION ALL
SELECT 'gym visit', date_trunc('minute', ci.swiped_at AT TIME ZONE 'Asia/Dubai'), l.name, 'door check-in'
FROM p JOIN pulsefit.card c ON c.member_id = p.member_id
JOIN pulsefit.check_in ci ON ci.card_id = c.card_id AND ci.result = 'allowed'
JOIN pulsefit.location l ON l.location_id = ci.location_id
WHERE ci.swiped_at >= p.as_of - interval '30 days' AND ci.swiped_at <= p.as_of
ORDER BY 2 DESC;

\echo '===== Q2 member 5000 (run 2, warm) ====='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
WITH p AS (SELECT 5000 AS member_id, now() AS as_of)
SELECT 'class', s.starts_at AT TIME ZONE 'Asia/Dubai', l.name, ct.name
FROM p JOIN pulsefit.booking b ON b.member_id = p.member_id AND b.status = 'attended'
JOIN pulsefit.class_session s ON s.class_session_id = b.class_session_id
JOIN pulsefit.location l ON l.location_id = s.location_id
JOIN pulsefit.class_type ct ON ct.class_type_id = s.class_type_id
WHERE s.starts_at >= p.as_of - interval '30 days' AND s.starts_at < p.as_of
UNION ALL
SELECT 'gym visit', date_trunc('minute', ci.swiped_at AT TIME ZONE 'Asia/Dubai'), l.name, 'door check-in'
FROM p JOIN pulsefit.card c ON c.member_id = p.member_id
JOIN pulsefit.check_in ci ON ci.card_id = c.card_id AND ci.result = 'allowed'
JOIN pulsefit.location l ON l.location_id = ci.location_id
WHERE ci.swiped_at >= p.as_of - interval '30 days' AND ci.swiped_at <= p.as_of
ORDER BY 2 DESC;
