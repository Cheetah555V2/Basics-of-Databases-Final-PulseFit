# ADR-1: Keep live data in PostgreSQL, copy door check-ins into DuckDB for weekly analytics

Status: DRAFT (17 Dec). Numbers come from D1. Q5 on 11 million rows is measured (D3, `perf/D3_RESULTS.md`); items marked TODO are still open.

## Context

PulseFit has 8 gyms in Dubai. Management wants weekly analytics on door check-ins, but the door and the booking transaction must never wait for a report.

| Item | Number (D1, with our assumptions) |
|---|---|
| Check-ins (`check_in`) | 30,000 a day, about 210,000 a week, about 11 million a year, about 4.4 GB with indexes. Bookings: at most 7,200 a day, about 1.0 GB a year |
| Peak writes per second | Check-in 10 (busiest hour is 25% of the day, about 2 per second, allowed 5 times that). Booking 50 |
| Reads per second | Peak 50 in total, average about 1. The door decision (card, membership, pack) peaks at about 10 |
| Freshness | Door, pack balance and booking: immediate. Weekly check-in analytics: 24 hours |
| Targets | Weekly analytics under 10 s; check-in write under 300 ms; raw check-ins kept 2 years; analytics files hold no names, phone, email or card numbers (only `person_key`, see Decision) |
| Failure | Database down 10 minutes: staff admit members by hand, readers keep their swipes and send them later. RPO: 5 minutes for live data, 24 hours for the analytics copy |

A reader can send a swipe days after its `swiped_at`, so a resent or late swipe must not be counted twice (`reader_event_id`, unique).

## Options considered

1. **PostgreSQL only** (index on `swiped_at`). Pros: one system, always fresh; 210,000 rows a week is small. Cons: reports scan the server that takes swipes and bookings; slow over years of history. **Measured (D3, 10.96 million rows, local PostgreSQL 17):** Q5 over 28 days (789,000 rows) takes 3.0 s with no index, 0.6 s with the index on `swiped_at`, 0.4 s with a partial covering index (`swiped_at` including `location_id`, allowed swipes only). That is under the 10 s target. Each index costs 220 to 320 MB and is paid on every swipe (write cost not measured).
2. **PostgreSQL summary table** (counts per location, day and hour, refreshed nightly). Pros: tiny, fast, no second system. Cons: answers only questions we planned; a new question needs a new summary.
3. **DuckDB reading PostgreSQL live.** Pros: always fresh, no job. Cons: every report still loads the live server, so there is no isolation.
4. **DuckDB with a nightly copy** (chosen). Pros: reports never touch the live server; columnar storage suits group-by; history can outlive the 2 years in PostgreSQL; the copy can leave out names and contact details. Cons: a second system, a job, data up to 24 hours old.

## Decision

PostgreSQL stays the single source of truth. DuckDB holds a read-only copy of check-ins in a wide table `check_in_wide` (location name, Dubai date and hour filled in; no names, phone, email or card numbers). Every night a job reads the last 7 days of the view `check_in_for_job` and inserts only rows whose `reader_event_id` is not yet loaded. The job connects as the role `analytics_job` (`D2_3_rls.sql`), which can read only that view and has no right on `check_in`, `card` or `member`, so a bug cannot copy a name, phone or card number.

The copy keeps `person_key`, an HMAC of `member_id`, so management can count how many different people check in. A card replaced mid-week keeps the same key; without the secret the key cannot be turned back into a member. The job sets the secret for its session (it is not stored in the database or the DuckDB file; if it is missing, the view fails). Only head office opens the DuckDB file.

- **Match on `reader_event_id`, not "id greater than the last one":** ids become visible at commit in a different order, so the second rule can skip a late row for good. The first cannot, and running the job twice adds nothing.
- **7-day window:** covers a reader offline for a few days; about 210,000 rows read a night (TODO: time it).

We chose option 4 over option 1 for isolation, long history and keeping personal data out of the analytics file, **not for speed**: D3 shows PostgreSQL alone answers Q5 on a year of check-ins in under 1 s with an index. **Not yet measured:** check-in write time (95th percentile) while Q5 runs, whether DuckDB is faster, and the time of the 7-day copy. If reports do not slow the door, option 1 with the partial index is simpler and we will say so at the defence.

## Consequences

- **Easier:** weekly reports run without touching the live database; history can outlive 2 years; the copy holds no names, contact details or card numbers.
- **Harder:** the copy is pseudonymous, not anonymous: the file has no row level security (head office only, set by where it is stored), and whoever holds the file and the secret could link a `person_key` to a member by trying member ids; changing the secret breaks the link to older history. Counting by membership plan needs `plan_id` in the view (not built); questions about blocked cards stay in PostgreSQL; a retention rule for the file is not decided. Also: the nightly job must be monitored (compare rows per day in both systems; a difference is an alert; re-running is safe). Reports are up to 24 hours old (accepted in D1). A swipe more than 7 days late is not copied; the count comparison shows it. DuckDB has one writer, the job. The 5-minute RPO needs point-in-time recovery on the managed PostgreSQL (the Free plan has none); test a restore before go-live.
- **Revisit if:** check-in writes stay under 300 ms at the 95th percentile while Q5 runs on PostgreSQL (the other half of this condition, Q5 under 10 s on 11 million rows, is met; then use option 1 or 2); readers can be offline more than 7 days; management wants data fresher than 24 hours; check-in writes stay above 10 per second or the database passes 5.4 GB by a clear margin.
