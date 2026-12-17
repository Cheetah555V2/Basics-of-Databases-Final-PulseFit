-- pgbench script: Q5 (peak check-in hours per location, last 28 days), run again and again
WITH p AS (SELECT now() AS as_of, 28 AS days),
hourly AS (
  SELECT ci.location_id, extract(hour FROM ci.swiped_at AT TIME ZONE 'Asia/Dubai')::int AS hour_of_day, count(*) AS check_ins
  FROM p JOIN pulsefit.check_in ci
    ON ci.swiped_at > p.as_of - p.days * interval '1 day' AND ci.swiped_at <= p.as_of AND ci.result = 'allowed'
  GROUP BY 1, 2),
ranked AS (SELECT h.*, row_number() OVER (PARTITION BY h.location_id ORDER BY h.check_ins DESC, h.hour_of_day) AS rnk FROM hourly h)
SELECT l.name, r.rnk, r.hour_of_day, r.check_ins
FROM ranked r JOIN pulsefit.location l USING (location_id) WHERE r.rnk <= 3 ORDER BY l.name, r.rnk;
