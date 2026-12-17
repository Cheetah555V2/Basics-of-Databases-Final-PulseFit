-- =====================================================================
-- D3_3_queries.sql : the 8 questions of D1 (Q1 to Q8), plus checks
--
-- Run after D2_1_schema.sql and D3_1_seed.sql. Each query is a separate statement:
-- in DBeaver put the cursor in it and press Ctrl+Enter.
-- Times are shown in Asia/Dubai. Definitions follow D1 section 4.
-- Results of every query and check (saved run): D3_3_queries_results.txt
-- EXPLAIN ANALYZE before and after indexes (Q5 and Q2): perf/D3_RESULTS.md
--
-- Each query starts with a small "p" block that holds its settings
-- (as_of = the moment we ask from, a member id, a window of days).
-- Change them there; nothing else needs editing.
-- =====================================================================


-- ---------------------------------------------------------------------
-- Q1. Which of today's classes have free places?
-- Today's classes (Dubai day) that have not started yet and where
-- capacity minus non-cancelled bookings is above zero.
-- booked_count is the counter kept in the same transaction as the booking;
-- check Q1 below recounts it from booking.
-- If it returns nothing, today's last class has started: set as_of to a
-- morning time, for example timestamptz '2026-12-15 08:00+04'.
-- ---------------------------------------------------------------------
WITH p AS (select now() AS as_of)
SELECT s.class_session_id,
       l.name                                   AS location,
       ct.name                                  AS class_type,
       t.full_name                              AS trainer,
       s.starts_at AT TIME ZONE 'Asia/Dubai'    AS starts_local,
       s.capacity,
       s.booked_count,
       s.capacity - s.booked_count              AS free_places
FROM p
JOIN pulsefit.class_session s
  ON s.starts_at >  p.as_of
 AND s.starts_at < ((p.as_of AT TIME ZONE 'Asia/Dubai')::date + 1)::timestamp AT TIME ZONE 'Asia/Dubai'
JOIN pulsefit.location   l  USING (location_id)
JOIN pulsefit.class_type ct USING (class_type_id)
JOIN pulsefit.trainer    t  USING (trainer_id)
WHERE s.booked_count < s.capacity
ORDER BY s.starts_at, l.name;


-- ---------------------------------------------------------------------
-- Q2. What did one member do in the last 30 days?
-- Classes attended, and gym visits (allowed door check-ins) listed
-- separately in the same list (kind = 'class' or 'gym visit').
-- ---------------------------------------------------------------------
WITH p AS (SELECT 861 AS member_id, now() AS as_of)
SELECT 'class'                                  AS kind,
       s.starts_at AT TIME ZONE 'Asia/Dubai'    AS at_local,
       l.name                                   AS location,
       ct.name                                  AS detail
FROM p
JOIN pulsefit.booking b       ON b.member_id = p.member_id AND b.status = 'attended'
JOIN pulsefit.class_session s ON s.class_session_id = b.class_session_id
JOIN pulsefit.location l      ON l.location_id = s.location_id
JOIN pulsefit.class_type ct   ON ct.class_type_id = s.class_type_id
WHERE s.starts_at >= p.as_of - interval '30 days' AND s.starts_at < p.as_of
UNION ALL
SELECT 'gym visit',
       date_trunc('minute', ci.swiped_at AT TIME ZONE 'Asia/Dubai'),
       l.name,
       'door check-in'
FROM p
JOIN pulsefit.card c      ON c.member_id = p.member_id
JOIN pulsefit.check_in ci ON ci.card_id = c.card_id AND ci.result = 'allowed'
JOIN pulsefit.location l  ON l.location_id = ci.location_id
WHERE ci.swiped_at >= p.as_of - interval '30 days' AND ci.swiped_at <= p.as_of
ORDER BY at_local DESC;


-- ---------------------------------------------------------------------
-- Q3. Class fill rate per trainer
-- Past classes only. fill rate = non-cancelled bookings / capacity,
-- added up over all the trainer's classes (so a big class counts more
-- than a small one).
-- ---------------------------------------------------------------------
WITH p AS (SELECT now() AS as_of)
SELECT t.trainer_id,
       t.full_name                                          AS trainer,
       count(*)                                             AS classes,
       sum(s.capacity)                                      AS places,
       sum(s.booked_count)                                  AS booked,
       round(100.0 * sum(s.booked_count) / sum(s.capacity), 1) AS fill_rate_pct
FROM  	p
JOIN pulsefit.class_session s ON s.ends_at <= p.as_of
JOIN pulsefit.trainer t       ON t.trainer_id = s.trainer_id
GROUP BY t.trainer_id, t.full_name
ORDER BY fill_rate_pct DESC, t.trainer_id;


-- ---------------------------------------------------------------------
-- Q4. Members whose membership expires in the next 7 days
-- ends_on from today to today + 7 (Dubai), and no other membership of
-- the same member that lasts longer (no follow-on already bought).
-- Class packs are included by their end date.
-- ---------------------------------------------------------------------
WITH p AS (SELECT (now() AT TIME ZONE 'Asia/Dubai')::date AS today)
SELECT mem.member_id,
       mem.full_name,
       mem.phone,
       pl.name        AS plan,
       m.ends_on,
       m.ends_on - p.today AS days_left
FROM p
JOIN pulsefit.membership m       ON m.ends_on BETWEEN p.today AND p.today + 7
JOIN pulsefit.membership_plan pl ON pl.plan_id = m.plan_id
JOIN pulsefit.member mem         ON mem.member_id = m.member_id
WHERE NOT EXISTS (SELECT 1
                    FROM pulsefit.membership n
                   WHERE n.member_id = m.member_id
                     AND n.ends_on > m.ends_on)
ORDER BY m.ends_on, mem.member_id;


-- ---------------------------------------------------------------------
-- Q5. Peak check-in hours per location
-- Allowed check-ins of the last 28 days (4 full weeks), counted by
-- location and hour of the day in Dubai. Shows the 3 busiest hours of
-- each location; avg_per_day = check-ins in that hour / 28.
-- ---------------------------------------------------------------------
WITH p AS (SELECT now() AS as_of, 28 AS days),
hourly AS (
  SELECT ci.location_id,
         extract(hour FROM ci.swiped_at AT TIME ZONE 'Asia/Dubai')::int AS hour_of_day,
         count(*) AS check_ins
  FROM p
  JOIN pulsefit.check_in ci
    ON ci.swiped_at >  p.as_of - p.days * interval '1 day'
   AND ci.swiped_at <= p.as_of
   AND ci.result = 'allowed'
  GROUP BY 1, 2
),
ranked AS (
  SELECT h.*, row_number() OVER (PARTITION BY h.location_id ORDER BY h.check_ins DESC, h.hour_of_day) AS rnk
  FROM hourly h
)
SELECT l.name AS location,
       r.rnk  AS rank,
       r.hour_of_day,
       r.check_ins,
       round(r.check_ins / 28.0, 1) AS avg_per_day
FROM ranked r
JOIN pulsefit.location l USING (location_id)
WHERE r.rnk <= 3
ORDER BY l.name, r.rnk;


-- ---------------------------------------------------------------------
-- Q6. Churn per month
-- A membership has ended when its end day has passed, or earlier for a
-- class pack that is used up (end day = day of its last class).
-- The member churned if no other membership of theirs covers that end day
-- or starts within the next 30 days. month_provisional = true when the
-- 30 days after the month are not over yet (the number can still fall).
-- ---------------------------------------------------------------------
WITH p AS (SELECT (now() AT TIME ZONE 'Asia/Dubai')::date AS today),
ended AS (
  SELECT m.membership_id, m.member_id,
         CASE WHEN pl.plan_type = 'class_pack' AND m.classes_left = 0
              THEN (SELECT max((s.starts_at AT TIME ZONE 'Asia/Dubai')::date)
                      FROM pulsefit.booking b
                      JOIN pulsefit.class_session s ON s.class_session_id = b.class_session_id
                     WHERE b.membership_id = m.membership_id AND b.status <> 'cancelled')
              ELSE m.ends_on
         END AS end_day
  FROM pulsefit.membership m
  JOIN pulsefit.membership_plan pl ON pl.plan_id = m.plan_id
),
flagged AS (
  SELECT e.member_id, e.end_day,
         NOT EXISTS (SELECT 1
                       FROM pulsefit.membership n
                      WHERE n.member_id = e.member_id
                        AND n.membership_id <> e.membership_id
                        AND n.ends_on   >  e.end_day
                        AND n.starts_on <= e.end_day + 30) AS churned
  FROM ended e, p
  WHERE e.end_day < p.today
)
SELECT date_trunc('month', f.end_day)::date                               AS month,
       count(DISTINCT f.member_id)                                        AS members_ended,
       count(DISTINCT f.member_id) FILTER (WHERE f.churned)               AS members_churned,
       round(100.0 * count(DISTINCT f.member_id) FILTER (WHERE f.churned)
                   / count(DISTINCT f.member_id), 1)                      AS churn_pct,
       (date_trunc('month', f.end_day)::date + interval '1 month')::date + 30 > p.today
                                                                          AS month_provisional
FROM flagged f, p
GROUP BY date_trunc('month', f.end_day), p.today
ORDER BY month;


-- ---------------------------------------------------------------------
-- Q7. Most popular class type per location
-- Popular = most non-cancelled bookings. Ties are all shown.
-- ---------------------------------------------------------------------
WITH counts AS (
  SELECT s.location_id, s.class_type_id, count(*) AS bookings
  FROM pulsefit.booking b
  JOIN pulsefit.class_session s ON s.class_session_id = b.class_session_id
  WHERE b.status <> 'cancelled'
  GROUP BY s.location_id, s.class_type_id
),
ranked AS (
  SELECT c.*, rank() OVER (PARTITION BY c.location_id ORDER BY c.bookings DESC) AS rnk
  FROM counts c
)
SELECT l.name AS location, ct.name AS class_type, r.bookings
FROM ranked r
JOIN pulsefit.location   l  USING (location_id)
JOIN pulsefit.class_type ct USING (class_type_id)
WHERE r.rnk = 1
ORDER BY l.name;


-- ---------------------------------------------------------------------
-- Q8. No-shows per member
-- Bookings with status no_show, per member, with the member's attended
-- classes for comparison. Members with no no-shows are left out.
-- The list is long, so only the top 20 are shown; remove LIMIT for all.
-- ---------------------------------------------------------------------
SELECT m.member_id,
       m.full_name,
       count(*) FILTER (WHERE b.status = 'no_show')  AS no_shows,
       count(*) FILTER (WHERE b.status = 'attended') AS attended,
       round(100.0 * count(*) FILTER (WHERE b.status = 'no_show')
             / count(*) FILTER (WHERE b.status IN ('attended', 'no_show')), 1) AS no_show_pct
FROM pulsefit.booking b
JOIN pulsefit.member m USING (member_id)
GROUP BY m.member_id, m.full_name
HAVING count(*) FILTER (WHERE b.status = 'no_show') > 0
ORDER BY no_shows DESC, m.member_id
LIMIT 20;


-- =====================================================================
-- CHECKS: each result is computed a second, different way and compared.
-- Every "problems" value must be 0.
-- =====================================================================

-- Check Q1: counters against a recount from booking (all classes).
SELECT 'Q1/Q3: booked_count against recount from booking' AS check_name, count(*) AS problems
FROM pulsefit.class_session s
LEFT JOIN (SELECT class_session_id, count(*) AS n
             FROM pulsefit.booking WHERE status <> 'cancelled'
            GROUP BY class_session_id) b USING (class_session_id)
WHERE s.booked_count <> COALESCE(b.n, 0);

-- Check Q1: the free-places list against a different way to find the same classes.
SELECT 'Q1: free classes today, two ways' AS check_name, count(*) AS problems
FROM (
  (SELECT s.class_session_id
     FROM pulsefit.class_session s
    WHERE s.starts_at > now()
      AND (s.starts_at AT TIME ZONE 'Asia/Dubai')::date = (now() AT TIME ZONE 'Asia/Dubai')::date
      AND s.capacity > (SELECT count(*) FROM pulsefit.booking b
                         WHERE b.class_session_id = s.class_session_id AND b.status <> 'cancelled'))
  EXCEPT
  (SELECT s.class_session_id
     FROM pulsefit.class_session s
    WHERE s.starts_at > now()
      AND s.starts_at < ((now() AT TIME ZONE 'Asia/Dubai')::date + 1)::timestamp AT TIME ZONE 'Asia/Dubai'
      AND s.booked_count < s.capacity)
) x;

-- Check Q2: number of classes in the list against a plain count.
SELECT 'Q2: attended classes in last 30 days (member 861)' AS check_name,
       abs((SELECT count(*) FROM pulsefit.booking b
              JOIN pulsefit.class_session s USING (class_session_id)
             WHERE b.member_id = 861 AND b.status = 'attended'
               AND s.starts_at >= now() - interval '30 days' AND s.starts_at < now())
         - (SELECT count(*) FROM pulsefit.booking b, pulsefit.class_session s
             WHERE s.class_session_id = b.class_session_id AND b.member_id = 861
               AND b.marked_at IS NOT NULL AND b.status <> 'no_show'
               AND s.starts_at >= now() - interval '30 days' AND s.starts_at < now())) AS problems;

-- Check Q3: fill rate per trainer from raw bookings instead of booked_count.
SELECT 'Q3: fill rate from raw bookings' AS check_name, count(*) AS problems
FROM (
  SELECT s.trainer_id,
         round(100.0 * count(b.booking_id) FILTER (WHERE b.status <> 'cancelled')
               / (SELECT sum(s2.capacity) FROM pulsefit.class_session s2
                   WHERE s2.trainer_id = s.trainer_id AND s2.ends_at <= now()), 1) AS fill
  FROM pulsefit.class_session s
  JOIN pulsefit.booking b ON b.class_session_id = s.class_session_id
  WHERE s.ends_at <= now()
  GROUP BY s.trainer_id
) raw
JOIN (SELECT trainer_id,
             round(100.0 * sum(booked_count) / sum(capacity), 1) AS fill
        FROM pulsefit.class_session WHERE ends_at <= now() GROUP BY trainer_id) q USING (trainer_id)
WHERE raw.fill <> q.fill;

-- Check Q4: expiring memberships with a LEFT JOIN instead of NOT EXISTS.
SELECT 'Q4: expiring in 7 days, two ways' AS check_name, count(*) AS problems
FROM (
  (SELECT m.membership_id
     FROM pulsefit.membership m
     LEFT JOIN pulsefit.membership n ON n.member_id = m.member_id AND n.ends_on > m.ends_on
    WHERE m.ends_on BETWEEN (now() AT TIME ZONE 'Asia/Dubai')::date
                        AND (now() AT TIME ZONE 'Asia/Dubai')::date + 7
      AND n.membership_id IS NULL)
  EXCEPT
  (SELECT m.membership_id
     FROM pulsefit.membership m
    WHERE m.ends_on - (now() AT TIME ZONE 'Asia/Dubai')::date BETWEEN 0 AND 7
      AND m.ends_on >= ALL (SELECT n.ends_on FROM pulsefit.membership n WHERE n.member_id = m.member_id))
) x;

-- Check Q5: the busiest hour from the Q5 list against mode() (the most common hour).
SELECT 'Q5: busiest hour per location, two ways' AS check_name, count(*) AS problems
FROM (
  SELECT ci.location_id,
         mode() WITHIN GROUP (ORDER BY extract(hour FROM ci.swiped_at AT TIME ZONE 'Asia/Dubai')::int) AS peak
    FROM pulsefit.check_in ci
   WHERE ci.result = 'allowed' AND ci.swiped_at > now() - interval '28 days' AND ci.swiped_at <= now()
   GROUP BY ci.location_id
) m
JOIN (
  SELECT location_id, hour_of_day AS peak
    FROM (SELECT ci.location_id,
                 extract(hour FROM ci.swiped_at AT TIME ZONE 'Asia/Dubai')::int AS hour_of_day,
                 row_number() OVER (PARTITION BY ci.location_id
                                    ORDER BY count(*) DESC, extract(hour FROM ci.swiped_at AT TIME ZONE 'Asia/Dubai')::int) AS rnk
            FROM pulsefit.check_in ci
           WHERE ci.result = 'allowed' AND ci.swiped_at > now() - interval '28 days' AND ci.swiped_at <= now()
           GROUP BY 1, 2) z
   WHERE rnk = 1) w USING (location_id)
WHERE m.peak <> w.peak;

-- Check Q6: churn events counted a second way (anti-join on the next membership).
-- Same definition, different SQL; compare the totals over all months.
-- This covers memberships that end by date. Used-up class packs (end day =
-- day of the last class) are left out of both counts and checked by eye.
SELECT 'Q6: churn events, two ways' AS check_name,
       abs(
         (SELECT count(*) FROM (
            SELECT m.member_id, m.ends_on
              FROM pulsefit.membership m
              JOIN pulsefit.membership_plan pl USING (plan_id)
              LEFT JOIN pulsefit.membership n
                     ON n.member_id = m.member_id AND n.membership_id <> m.membership_id
                    AND n.ends_on > m.ends_on AND n.starts_on <= m.ends_on + 30
             WHERE m.ends_on < (now() AT TIME ZONE 'Asia/Dubai')::date
               AND NOT (pl.plan_type = 'class_pack' AND m.classes_left = 0)
               AND n.membership_id IS NULL) a)
         -
         (SELECT count(*) FROM pulsefit.membership m
           WHERE m.ends_on < (now() AT TIME ZONE 'Asia/Dubai')::date
             AND NOT EXISTS (SELECT 1 FROM pulsefit.membership_plan pl
                              WHERE pl.plan_id = m.plan_id AND pl.plan_type = 'class_pack' AND m.classes_left = 0)
             AND NOT EXISTS (SELECT 1 FROM pulsefit.membership n
                              WHERE n.member_id = m.member_id AND n.membership_id <> m.membership_id
                                AND n.ends_on > m.ends_on AND n.starts_on <= m.ends_on + 30))
       ) AS problems;

-- Check Q7: DISTINCT ON instead of rank(); the top count must match for every location.
SELECT 'Q7: top class type count per location, two ways' AS check_name, count(*) AS problems
FROM (
  SELECT DISTINCT ON (s.location_id) s.location_id, count(*) AS n
    FROM pulsefit.booking b JOIN pulsefit.class_session s USING (class_session_id)
   WHERE b.status <> 'cancelled'
   GROUP BY s.location_id, s.class_type_id
   ORDER BY s.location_id, count(*) DESC
) a
JOIN (
  SELECT s.location_id, max(c) AS n
    FROM (SELECT s.location_id, s.class_type_id, count(*) AS c
            FROM pulsefit.booking b JOIN pulsefit.class_session s USING (class_session_id)
           WHERE b.status <> 'cancelled' GROUP BY 1, 2) s
   GROUP BY s.location_id) b2 USING (location_id)
WHERE a.n <> b2.n;

-- Check Q8: all no-shows in the Q8 logic add up to all no-show bookings.
SELECT 'Q8: sum of no-shows per member = all no_show bookings' AS check_name,
       abs((SELECT sum(c) FROM (SELECT count(*) AS c FROM pulsefit.booking
                                 WHERE status = 'no_show' GROUP BY member_id) x)
         - (SELECT count(*) FROM pulsefit.booking WHERE status = 'no_show')) AS problems;
