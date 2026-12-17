-- =====================================================================
-- D3_1_seed.sql : PulseFit realistic test data for D3
--
-- Run AFTER D2_1_schema.sql on the same database (psql -f D3_1_seed.sql, or the
-- DBeaver "Execute script" button, Alt+X). Safe to run again: it empties
-- the pulsefit tables first and then refills them, all in one transaction.
--
-- What it creates (default settings, about the same every run):
--   8 locations, 5 plans, 16 trainers, 17 staff (a front desk and a location
--   manager at each location, one head office), 8 class types, 2,000 members,
--   about 2,300 cards (some members also have an old blocked card),
--   about 5,000 memberships,
--   2,176 class sessions (68 days, 4 slots a day at each location),
--   about 25,000 bookings (the main event table; the brief asks for 1,000+),
--   about 12,000 door check-ins over the last 30 days (400 a day).
--
-- Dates are relative to the day you run it (Asia/Dubai), so "today's
-- classes" and "expires in 7 days" always have data. Q1 only lists classes
-- that have not started yet: if you run it after the last class of the day
-- (19:30 Dubai), today's list is empty. Test it with a time earlier in
-- the day, or change the slot times below.
--
-- Rules the data follows (the same ones as D1 and D2_1_schema.sql):
--   * A booking uses a membership of the same member, valid on class day.
--   * Class packs never go below zero. A cancelled booking returns the
--     class; a no-show does not.
--   * class_session.booked_count = bookings that are not cancelled.
--   * Past classes are attended, no_show or cancelled. Future classes are
--     booked or cancelled. A member has one booking per class and never two
--     classes at the same start time.
--   * A trainer never has two classes at the same time.
--
-- Seeded patterns so that the 8 queries have something to find:
--   * Each location has a favourite class type (Q7).
--   * Evening classes and some trainers fill up more (Q3).
--   * Every 11th member skips often (Q8).
--   * Memberships end and are or are not renewed (Q4, Q6).
--   * Door traffic peaks at 06-08 and 17-20; about 4% of swipes are denied (Q5).
--
-- Settings you may change: the seed_cfg table below.
-- =====================================================================

BEGIN;

SET LOCAL work_mem = '64MB';   -- small enough for a free hosted database

TRUNCATE pulsefit.staff, pulsefit.check_in, pulsefit.booking, pulsefit.class_session,
         pulsefit.class_type, pulsefit.trainer, pulsefit.membership,
         pulsefit.membership_plan, pulsefit.card, pulsefit.member,
         pulsefit.location
  RESTART IDENTITY CASCADE;

SELECT setseed(0.42);

CREATE TEMP TABLE seed_cfg ON COMMIT DROP AS
SELECT (now() AT TIME ZONE 'Asia/Dubai')::date AS today,   -- "today" in Dubai
       2000 AS n_members,
       60   AS past_days,          -- class sessions this many days back
       7    AS future_days,        -- and this many days ahead
       30   AS checkin_days,       -- days of door check-ins
       400  AS checkins_per_day;   -- same visit rate as D1 (about 0.3 swipes a day per valid member).
                                   -- The brief's 30,000 a day is for about 100,000 members; raise this to test scale.

-- ---------------------------------------------------------------------
-- 1. Small reference tables
-- ---------------------------------------------------------------------
INSERT INTO pulsefit.location (location_id, name, address) VALUES
  (1, 'Dubai Marina',     'Marina Walk, Dubai Marina, Dubai'),
  (2, 'Downtown',         'Sheikh Mohammed bin Rashid Blvd, Downtown Dubai, Dubai'),
  (3, 'JLT',              'Cluster D, Jumeirah Lakes Towers, Dubai'),
  (4, 'Business Bay',     'Bay Avenue, Business Bay, Dubai'),
  (5, 'Al Barsha',        'Al Barsha 1, Dubai'),
  (6, 'Deira',            'Al Rigga Road, Deira, Dubai'),
  (7, 'Dubai Hills',      'Dubai Hills Estate, Dubai'),
  (8, 'Jumeirah',         'Jumeirah Beach Road, Jumeirah 1, Dubai');

INSERT INTO pulsefit.membership_plan
  (plan_id, name, plan_type, price, duration_days, class_count) VALUES
  (1, 'Monthly Standard', 'monthly',    350.00,  30, NULL),
  (2, 'Monthly Premium',  'monthly',    550.00,  30, NULL),
  (3, 'Yearly',           'yearly',    3600.00, 365, NULL),
  (4, 'Class Pack 10',    'class_pack', 400.00,  90, 10),
  (5, 'Class Pack 20',    'class_pack', 700.00,  90, 20);

INSERT INTO pulsefit.class_type (class_type_id, name) VALUES
  (1, 'Yoga'), (2, 'Spin'), (3, 'HIIT'), (4, 'Pilates'),
  (5, 'Boxing'), (6, 'Zumba'), (7, 'Strength'), (8, 'Stretch');

INSERT INTO pulsefit.trainer (trainer_id, full_name, phone, email)
SELECT n,
       (ARRAY['Rashid','Dina','Marco','Leila','Sanjay','Olga','Karim','Jade'])[1 + n % 8]
         || ' ' ||
       (ARRAY['Haddad','Nair','Rossi','Petrova','Al Suwaidi','Khan','Moreau','Tan'])[1 + (n / 2) % 8],
       '+9715' || lpad((90000000 + n)::text, 8, '0'),
       'trainer' || n || '@pulsefit.example'
FROM generate_series(1, 16) n;

-- Staff: at each gym a front desk and a location manager, plus one head office (17 in all).
-- auth_user_id is a made-up login id. On Supabase, create the users in Authentication and
-- replace each uuid with that user's id (the c1 to c4 ones are the logins used by tests/rls).
INSERT INTO pulsefit.staff (auth_user_id, full_name, role, location_id) VALUES
  ('a0000000-0000-0000-0000-0000000000c1', 'Layla Haddad',     'front_desk',       1),
  ('a0000000-0000-0000-0000-0000000000c2', 'Omar Al Suwaidi',  'location_manager', 1),
  ('a0000000-0000-0000-0000-0000000000c3', 'Nadia Khan',       'location_manager', 2),
  ('a0000000-0000-0000-0000-0000000000c4', 'Fatima Rossi',     'head_office',      NULL),
  ('a0000000-0000-0000-0000-00000000e001', 'Karim Nair',       'front_desk',       2),
  ('a0000000-0000-0000-0000-00000000e002', 'Sara Petrova',     'front_desk',       3),
  ('a0000000-0000-0000-0000-00000000e003', 'Yusuf Moreau',     'location_manager', 3),
  ('a0000000-0000-0000-0000-00000000e004', 'Dina Tan',         'front_desk',       4),
  ('a0000000-0000-0000-0000-00000000e005', 'Marco Haddad',     'location_manager', 4),
  ('a0000000-0000-0000-0000-00000000e006', 'Aisha Nair',       'front_desk',       5),
  ('a0000000-0000-0000-0000-00000000e007', 'Rashid Rossi',     'location_manager', 5),
  ('a0000000-0000-0000-0000-00000000e008', 'Jade Khan',        'front_desk',       6),
  ('a0000000-0000-0000-0000-00000000e009', 'Hamdan Petrova',   'location_manager', 6),
  ('a0000000-0000-0000-0000-00000000e010', 'Leila Moreau',     'front_desk',       7),
  ('a0000000-0000-0000-0000-00000000e011', 'Sanjay Tan',       'location_manager', 7),
  ('a0000000-0000-0000-0000-00000000e012', 'Olga Al Suwaidi',  'front_desk',       8),
  ('a0000000-0000-0000-0000-00000000e013', 'Tariq Haddad',     'location_manager', 8);

-- ---------------------------------------------------------------------
-- 2. Members and cards
-- ---------------------------------------------------------------------
INSERT INTO pulsefit.member (member_id, full_name, phone, email, joined_on)
SELECT n,
       (ARRAY['Aisha','Omar','Fatima','Khalid','Layla','Hassan','Mariam','Yusuf','Noor','Zayed',
              'Sara','Ahmed','Priya','Rahul','Anna','James','Elena','Mohammed','Hana','Tariq'])[1 + (n * 7) % 20]
         || ' ' ||
       (ARRAY['Al Mansoori','Sharma','Hussein','Ivanova','Smith','Khoury','Patel','Rahman','Costa','Ali',
              'Fernandes','Nasser','Kumar','Bianchi','Abdullah','Lee','Haddad','Mirza','Novak','Said'])[1 + (n * 11 + n / 20) % 20],
       '+9715' || lpad(n::text, 8, '0'),
       'member' || n || '@example.com',
       c.today - floor(random() * 420)::int
FROM seed_cfg c, generate_series(1, (SELECT n_members FROM seed_cfg)) n;

-- One active card per member (card_id = member_id).
-- Every 6th long-standing member also has an older blocked card (lost card).
INSERT INTO pulsefit.card (card_id, member_id, card_number, status, issued_at)
SELECT m.member_id, m.member_id, 'PF' || lpad(m.member_id::text, 8, '0'), 'active',
       LEAST(((m.joined_on + CASE WHEN m.member_id % 6 = 0 AND m.joined_on < c.today - 60
                                  THEN 20 ELSE 0 END)::timestamp + interval '10 hours')
               AT TIME ZONE 'Asia/Dubai', now())
FROM pulsefit.member m, seed_cfg c;

INSERT INTO pulsefit.card (card_id, member_id, card_number, status, issued_at)
SELECT (SELECT n_members FROM seed_cfg) + row_number() OVER (ORDER BY m.member_id),
       m.member_id,
       'PF' || lpad(((SELECT n_members FROM seed_cfg) + row_number() OVER (ORDER BY m.member_id))::text, 8, '0'),
       'blocked',
       ((m.joined_on)::timestamp + interval '10 hours') AT TIME ZONE 'Asia/Dubai'
FROM pulsefit.member m, seed_cfg c
WHERE m.member_id % 6 = 0 AND m.joined_on < c.today - 60;

-- ---------------------------------------------------------------------
-- 3. Memberships: each member buys one after another. After each one the
--    member renews with probability 0.82, sometimes after a short gap.
--    Once a member does not renew the chain stops (that member has churned).
-- ---------------------------------------------------------------------
INSERT INTO pulsefit.membership
  (membership_id, member_id, plan_id, price_paid, starts_on, ends_on, classes_left)
SELECT row_number() OVER (ORDER BY z.member_id, z.slot),
       z.member_id, z.plan_id, z.price_paid, z.starts_on,
       z.starts_on + z.duration_days - 1,
       z.class_count                       -- full pack for now; reduced after the bookings
FROM (
  SELECT y.*,
         y.joined_on
           + COALESCE(sum(y.duration_days) OVER (PARTITION BY y.member_id ORDER BY y.slot
                         ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0)::int
           + sum(y.gap) OVER (PARTITION BY y.member_id ORDER BY y.slot
                         ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)::int AS starts_on,
         COALESCE(min((y.r_renew < 0.82)::int) OVER (PARTITION BY y.member_id ORDER BY y.slot
                         ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 1) AS previous_renewed
  FROM (
    SELECT x.member_id, x.joined_on, x.slot, x.r_renew, x.gap,
           pl.plan_id, pl.duration_days, pl.class_count,
           round(pl.price * CASE WHEN x.r_disc < 0.2 THEN 0.9 ELSE 1 END, 2) AS price_paid
    FROM (
      SELECT m.member_id, m.joined_on, g AS slot,
             random() AS r_renew,
             CASE WHEN g = 1 OR random() < 0.7 THEN 0 ELSE floor(random() * 20)::int END AS gap,
             random() AS r_disc,
             random() AS r_plan
      FROM pulsefit.member m
      CROSS JOIN generate_series(1, 14) g
    ) x
    JOIN pulsefit.membership_plan pl
      ON pl.plan_id = CASE WHEN x.r_plan < 0.30 THEN 1 WHEN x.r_plan < 0.55 THEN 2
                           WHEN x.r_plan < 0.65 THEN 3 WHEN x.r_plan < 0.85 THEN 4
                           ELSE 5 END
  ) y
) z, seed_cfg c
WHERE z.previous_renewed = 1
  AND z.starts_on <= c.today;

-- ---------------------------------------------------------------------
-- 4. Class sessions: 8 locations x 4 slots x every day in the window.
--    Trainers rotate so that no trainer has two classes at once.
-- ---------------------------------------------------------------------
CREATE TEMP TABLE slot (slot_no int PRIMARY KEY, start_time time NOT NULL) ON COMMIT DROP;
INSERT INTO slot VALUES (1, '07:00'), (2, '12:30'), (3, '18:00'), (4, '19:30');

INSERT INTO pulsefit.class_session
  (class_session_id, location_id, class_type_id, trainer_id, starts_at, ends_at, capacity, booked_count)
SELECT row_number() OVER (ORDER BY d.day, sl.slot_no, l.location_id),
       l.location_id,
       -- each location has a favourite class type (about 43% of its classes)
       CASE WHEN random() < 0.35 THEN 1 + (l.location_id * 3) % 8
            ELSE 1 + floor(random() * 8)::int END,
       1 + (l.location_id + sl.slot_no * 3 + d.day_no * 5) % 16,
       (d.day + sl.start_time) AT TIME ZONE 'Asia/Dubai',
       (d.day + sl.start_time + interval '1 hour') AT TIME ZONE 'Asia/Dubai',
       (ARRAY[12, 15, 20, 25, 30])[1 + floor(random() * 5)::int],
       0
FROM (SELECT g::date AS day, row_number() OVER (ORDER BY g)::int AS day_no
      FROM seed_cfg c,
           generate_series((c.today - c.past_days)::timestamp,
                           (c.today + c.future_days)::timestamp, interval '1 day') g) d
CROSS JOIN pulsefit.location l
CROSS JOIN slot sl;

-- ---------------------------------------------------------------------
-- 5. Bookings
--    a) how many places each class fills (k)
--    b) pick k members at random whose membership is valid on that day
--    c) drop a second class at the same start time for the same member
--    d) give a status, and keep a class pack from going past its size
-- ---------------------------------------------------------------------
CREATE TEMP TABLE sess ON COMMIT DROP AS
SELECT t.class_session_id, t.starts_at, t.ends_at, t.day, t.forced_full,
       greatest(1, round(t.capacity::float8 *
         CASE WHEN t.forced_full THEN 1.0::float8          -- about 8% of classes are full
              ELSE least(1.0::float8, greatest(0.05::float8,
                     0.15 + random() * 0.75
                     + CASE WHEN extract(hour FROM t.starts_at AT TIME ZONE 'Asia/Dubai') >= 18
                            THEN 0.12 ELSE 0 END           -- evenings are busier
                     + CASE WHEN t.trainer_id % 4 = 0 THEN 0.12
                            WHEN t.trainer_id % 5 = 0 THEN -0.10
                            ELSE 0 END))                   -- some trainers draw more
         END))::int AS k
FROM (SELECT s.*, (s.starts_at AT TIME ZONE 'Asia/Dubai')::date AS day,
             random() < 0.08 AS forced_full
      FROM pulsefit.class_session s) t;

CREATE TEMP TABLE picked ON COMMIT DROP AS
SELECT x.class_session_id, x.starts_at, x.ends_at, x.forced_full,
       x.membership_id, x.member_id, x.pack_size
FROM (
  SELECT s.class_session_id, s.starts_at, s.ends_at, s.k, s.forced_full,
         ms.membership_id, ms.member_id, pl.class_count AS pack_size,
         row_number() OVER (PARTITION BY s.class_session_id ORDER BY random()) AS rn
  FROM sess s
  JOIN pulsefit.membership ms ON s.day BETWEEN ms.starts_on AND ms.ends_on
  JOIN pulsefit.membership_plan pl ON pl.plan_id = ms.plan_id
) x
WHERE x.rn <= x.k;

CREATE TEMP TABLE bk ON COMMIT DROP AS
SELECT d.class_session_id, d.starts_at, d.ends_at, d.membership_id, d.member_id, d.pack_size,
       -- a full class keeps all its places (no cancellations), so it ends up full
       CASE WHEN d.ends_at <= now() THEN
              CASE WHEN d.r < 0.10 AND NOT d.forced_full THEN 'cancelled'
                   WHEN d.r < 0.10 + CASE WHEN d.member_id % 11 = 0 THEN 0.35 ELSE 0.08 END
                        THEN 'no_show'
                   ELSE 'attended' END
            ELSE CASE WHEN d.r < 0.08 AND NOT d.forced_full THEN 'cancelled' ELSE 'booked' END
       END AS status
FROM (SELECT p.*, random() AS r,
             row_number() OVER (PARTITION BY p.member_id, p.starts_at ORDER BY random()) AS dup
      FROM picked p) d
WHERE d.dup = 1;

-- A pack of 10 allows 10 classes that are not cancelled; later ones are dropped.
INSERT INTO pulsefit.booking
  (booking_id, class_session_id, member_id, membership_id, status, booked_at, cancelled_at, marked_at)
SELECT row_number() OVER (ORDER BY q.starts_at, q.class_session_id, q.member_id),
       q.class_session_id, q.member_id, q.membership_id, q.status,
       q.booked_at,
       CASE WHEN q.status = 'cancelled'
            THEN q.booked_at + (LEAST(q.starts_at, now()) - q.booked_at) * q.r2 END,
       CASE WHEN q.status IN ('attended', 'no_show')
            THEN LEAST(q.ends_at + q.r3 * interval '20 minutes', now()) END
FROM (
  SELECT z.*,
         LEAST(z.starts_at - interval '30 minutes' - z.r1 * interval '7 days',
               now() - interval '1 minute') AS booked_at
  FROM (
    SELECT b.*, random() AS r1, random() AS r2, random() AS r3,
           count(*) FILTER (WHERE b.status <> 'cancelled')
             OVER (PARTITION BY b.membership_id ORDER BY b.starts_at, b.class_session_id) AS used
    FROM bk b
  ) z
  WHERE z.status = 'cancelled' OR z.pack_size IS NULL OR z.used <= z.pack_size
) q;

-- Counters kept by the application: both can be recounted from booking.
UPDATE pulsefit.class_session s
   SET booked_count = c.n
  FROM (SELECT class_session_id, count(*)::int AS n
          FROM pulsefit.booking WHERE status <> 'cancelled'
         GROUP BY class_session_id) c
 WHERE c.class_session_id = s.class_session_id;

UPDATE pulsefit.membership m
   SET classes_left = pl.class_count
         - (SELECT count(*) FROM pulsefit.booking b
             WHERE b.membership_id = m.membership_id AND b.status <> 'cancelled')::int
  FROM pulsefit.membership_plan pl
 WHERE pl.plan_id = m.plan_id AND pl.plan_type = 'class_pack';

-- ---------------------------------------------------------------------
-- 6. Door check-ins (the 30,000-a-day table, scaled by seed_cfg)
--    Mostly members with a valid membership and an active card, about 4%
--    from any card, so some swipes are denied (expired or blocked).
-- ---------------------------------------------------------------------
CREATE TEMP TABLE hour_cum ON COMMIT DROP AS
SELECT h, sum(w) OVER (ORDER BY h) - w AS lo, sum(w) OVER (ORDER BY h) AS hi, sum(w) OVER () AS tot
FROM (VALUES (5,2),(6,8),(7,12),(8,8),(9,5),(10,4),(11,4),(12,6),(13,5),(14,3),
             (15,3),(16,5),(17,10),(18,14),(19,12),(20,7),(21,4)) AS t(h, w);

CREATE TEMP TABLE days ON COMMIT DROP AS
SELECT g::date AS day
FROM seed_cfg c,
     generate_series((c.today - c.checkin_days + 1)::timestamp, c.today::timestamp, interval '1 day') g;

CREATE TEMP TABLE valid_cards ON COMMIT DROP AS
SELECT d.day, array_agg(c.card_id) AS cards
FROM days d
JOIN pulsefit.membership ms ON d.day BETWEEN ms.starts_on AND ms.ends_on
JOIN pulsefit.card c ON c.member_id = ms.member_id AND c.status = 'active'
GROUP BY d.day;

CREATE TEMP TABLE ev ON COMMIT DROP AS
SELECT n.day, gs AS i,
       random() AS r_hour, random() AS r_min, random() AS r_card,
       random() AS r_loc,  random() AS r_den
FROM (SELECT d.day, round(c.checkins_per_day * (0.85 + random() * 0.3))::int AS n
      FROM days d, seed_cfg c) n,
     generate_series(1, n.n) gs;

INSERT INTO pulsefit.check_in
  (check_in_id, card_id, location_id, swiped_at, result, reader_event_id)
SELECT u.rn, u.card_id, u.location_id, u.swiped_at, u.result,
       md5('pulsefit-check-in-' || u.rn)::uuid
FROM (
  SELECT row_number() OVER (ORDER BY t.swiped_at, t.i) AS rn,
         t.card_id, t.swiped_at,
         CASE WHEN t.r_loc < 0.7 THEN 1 + t.member_id % 8
              ELSE 1 + floor(random() * 8)::int END AS location_id,
         CASE WHEN t.card_status = 'active'
                   AND EXISTS (SELECT 1 FROM pulsefit.membership ms
                                WHERE ms.member_id = t.member_id
                                  AND t.day BETWEEN ms.starts_on AND ms.ends_on)
              THEN 'allowed' ELSE 'denied' END AS result
  FROM (
    SELECT r.*, c.member_id, c.status AS card_status
    FROM (
      SELECT e.day, e.i, e.r_loc,
             CASE WHEN e.r_den < 0.04
                  THEN a.ids[1 + floor(e.r_card * cardinality(a.ids))::int]
                  ELSE v.cards[1 + floor(e.r_card * cardinality(v.cards))::int] END AS card_id,
             (e.day + h.h * interval '1 hour' + e.r_min * interval '1 hour')
               AT TIME ZONE 'Asia/Dubai' AS swiped_at
      FROM ev e
      JOIN valid_cards v ON v.day = e.day
      CROSS JOIN (SELECT array_agg(card_id) AS ids FROM pulsefit.card) a
      JOIN hour_cum h ON e.r_hour * h.tot >= h.lo AND e.r_hour * h.tot < h.hi
    ) r
    JOIN pulsefit.card c ON c.card_id = r.card_id
    WHERE r.swiped_at <= now()
  ) t
) u
ORDER BY u.rn;

-- ---------------------------------------------------------------------
-- 7. Move the identity counters past the ids we inserted by hand
-- ---------------------------------------------------------------------
SELECT setval(pg_get_serial_sequence('pulsefit.location',        'location_id'),      max(location_id))      FROM pulsefit.location;
SELECT setval(pg_get_serial_sequence('pulsefit.member',          'member_id'),        max(member_id))        FROM pulsefit.member;
SELECT setval(pg_get_serial_sequence('pulsefit.card',            'card_id'),          max(card_id))          FROM pulsefit.card;
SELECT setval(pg_get_serial_sequence('pulsefit.membership_plan', 'plan_id'),          max(plan_id))          FROM pulsefit.membership_plan;
SELECT setval(pg_get_serial_sequence('pulsefit.membership',      'membership_id'),    max(membership_id))    FROM pulsefit.membership;
SELECT setval(pg_get_serial_sequence('pulsefit.trainer',         'trainer_id'),       max(trainer_id))       FROM pulsefit.trainer;
SELECT setval(pg_get_serial_sequence('pulsefit.staff',           'staff_id'),         max(staff_id))         FROM pulsefit.staff;
SELECT setval(pg_get_serial_sequence('pulsefit.class_type',     'class_type_id'),    max(class_type_id))    FROM pulsefit.class_type;
SELECT setval(pg_get_serial_sequence('pulsefit.class_session',   'class_session_id'), max(class_session_id)) FROM pulsefit.class_session;
SELECT setval(pg_get_serial_sequence('pulsefit.booking',         'booking_id'),       max(booking_id))       FROM pulsefit.booking;
SELECT setval(pg_get_serial_sequence('pulsefit.check_in',        'check_in_id'),      max(check_in_id))      FROM pulsefit.check_in;

COMMIT;

ANALYZE;

-- =====================================================================
-- Checks. Every "violations" value must be 0.
-- =====================================================================
SELECT 'class_session.booked_count differs from real count' AS check_name, count(*) AS violations
FROM pulsefit.class_session s
WHERE s.booked_count <> (SELECT count(*) FROM pulsefit.booking b
                          WHERE b.class_session_id = s.class_session_id AND b.status <> 'cancelled')
UNION ALL
SELECT 'class pack classes_left differs from plan minus bookings', count(*)
FROM pulsefit.membership m
JOIN pulsefit.membership_plan pl USING (plan_id)
WHERE pl.plan_type = 'class_pack'
  AND m.classes_left <> pl.class_count - (SELECT count(*) FROM pulsefit.booking b
                                           WHERE b.membership_id = m.membership_id
                                             AND b.status <> 'cancelled')
UNION ALL
SELECT 'booking with membership not valid on the class day', count(*)
FROM pulsefit.booking b
JOIN pulsefit.class_session s USING (class_session_id)
JOIN pulsefit.membership m USING (membership_id)
WHERE (s.starts_at AT TIME ZONE 'Asia/Dubai')::date NOT BETWEEN m.starts_on AND m.ends_on
UNION ALL
SELECT 'booking made at or after class start', count(*)
FROM pulsefit.booking b
JOIN pulsefit.class_session s USING (class_session_id)
WHERE b.booked_at >= s.starts_at
UNION ALL
SELECT 'cancelled after class start', count(*)
FROM pulsefit.booking b
JOIN pulsefit.class_session s USING (class_session_id)
WHERE b.cancelled_at >= s.starts_at
UNION ALL
SELECT 'attended or no_show on a class that has not ended', count(*)
FROM pulsefit.booking b
JOIN pulsefit.class_session s USING (class_session_id)
WHERE b.status IN ('attended', 'no_show') AND s.ends_at > now()
UNION ALL
SELECT 'booked on a class that has already ended', count(*)
FROM pulsefit.booking b
JOIN pulsefit.class_session s USING (class_session_id)
WHERE b.status = 'booked' AND s.ends_at <= now()
UNION ALL
SELECT 'member with two bookings at the same start time', count(*)
FROM (SELECT b.member_id, s.starts_at
        FROM pulsefit.booking b JOIN pulsefit.class_session s USING (class_session_id)
       WHERE b.status <> 'cancelled'
       GROUP BY 1, 2 HAVING count(*) > 1) x
UNION ALL
SELECT 'check_in in the future', count(*) FROM pulsefit.check_in WHERE swiped_at > now();

SELECT 'location' AS table_name, count(*) AS row_count FROM pulsefit.location
UNION ALL SELECT 'member',          count(*) FROM pulsefit.member
UNION ALL SELECT 'card',            count(*) FROM pulsefit.card
UNION ALL SELECT 'membership_plan', count(*) FROM pulsefit.membership_plan
UNION ALL SELECT 'membership',      count(*) FROM pulsefit.membership
UNION ALL SELECT 'trainer',         count(*) FROM pulsefit.trainer
UNION ALL SELECT 'staff',           count(*) FROM pulsefit.staff
UNION ALL SELECT 'class_type',      count(*) FROM pulsefit.class_type
UNION ALL SELECT 'class_session',   count(*) FROM pulsefit.class_session
UNION ALL SELECT 'booking',         count(*) FROM pulsefit.booking
UNION ALL SELECT 'check_in',        count(*) FROM pulsefit.check_in;
