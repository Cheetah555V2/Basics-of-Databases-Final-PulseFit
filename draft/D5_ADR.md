# ADR-1: Keep live data in PostgreSQL, copy door check-ins into DuckDB for weekly analytics

Status: DRAFT for Checkpoint 2 (15 Dec). Numbers come from D1. Items marked TODO need D3 measurements.

## Context

PulseFit has 8 gyms in Dubai. Management wants weekly analytics on door check-ins, but the door and the booking transaction must never wait for a report.

| Item | Number (D1, with our assumptions) |
|---|---|
| Check-ins (`check_in`) | 30,000 a day, about 210,000 a week, about 11 million a year, about 4.4 GB with indexes. Bookings: at most 7,200 a day, about 1.0 GB a year |
| Peak writes per second | Check-in 10 (busiest hour is 25% of the day, about 2 per second, allowed 5 times that). Booking 50 |
| Reads per second | Peak 50 in total, average about 1. The door decision (card, membership, pack) peaks at about 10 |
| Freshness | Door, pack balance and booking: immediate. Weekly check-in analytics: 24 hours |
| Targets | Weekly analytics under 10 s; check-in write under 300 ms; raw check-ins kept 2 years; analytics files hold no names or card numbers |
| Failure | Database down 10 minutes: staff admit members by hand, readers keep their swipes and send them later. RPO: 5 minutes for live data, 24 hours for the analytics copy |

A reader can send a swipe days after its `swiped_at`, so a resent or late swipe must not be counted twice (`reader_event_id`, unique).

## Options considered

1. **PostgreSQL only** (index on `swiped_at`). Pros: one system, always fresh; 210,000 rows a week is small. Cons: reports scan the server that takes swipes and bookings; slow over years of history. TODO: measure Q5 on 11 million rows.
2. **PostgreSQL summary table** (counts per location, day and hour, refreshed nightly). Pros: tiny, fast, no second system. Cons: answers only questions we planned; a new question needs a new summary.
3. **DuckDB reading PostgreSQL live.** Pros: always fresh, no job. Cons: every report still loads the live server, so there is no isolation.
4. **DuckDB with a nightly copy** (chosen). Pros: reports never touch the live server; columnar storage suits group-by; history can outlive the 2 years in PostgreSQL; the copy can leave out personal data. Cons: a second system, a job, data up to 24 hours old.

## Decision

PostgreSQL stays the single source of truth. DuckDB holds a read-only copy of check-ins in a wide table `check_in_wide` (location name, Dubai date and hour filled in; no names, no card numbers). Every night a job reads the last 7 days of `check_in` through the database role `analytics_job` (`D2_3_rls.sql`), which has no right on `card_id`, and inserts only rows whose `reader_event_id` is not yet loaded.

- **Match on `reader_event_id`, not "id greater than the last one":** ids become visible at commit in a different order, so the second rule can skip a late row for good. The first cannot, and running the job twice adds nothing.
- **7-day window:** covers a reader offline for a few days; about 210,000 rows read a night (TODO: time it).

We chose option 4 over option 1 for isolation and long history, not because PostgreSQL cannot do the job today. **Not yet measured:** that reports would slow the door, and that DuckDB answers Q5 faster. If D3 shows PostgreSQL alone is enough, option 1 or 2 is simpler and we will say so at the defence.

## Consequences

- **Easier:** weekly reports run without touching the live database; history can outlive 2 years; the copy holds no personal data.
- **Harder:** the nightly job must be monitored (compare rows per day in both systems; a difference is an alert; re-running is safe). Reports are up to 24 hours old (accepted in D1). A swipe more than 7 days late is not copied; the count comparison shows it. DuckDB has one writer, the job. The 5-minute RPO needs point-in-time recovery on the managed PostgreSQL (the Free plan has none); test a restore before go-live.
- **Revisit if:** Q5 on 11 million rows runs under 10 s while check-in writes stay under 300 ms at the 95th percentile (then use option 1 or 2); readers can be offline more than 7 days; management wants data fresher than 24 hours; check-in writes stay above 10 per second or the database passes 5.4 GB by a clear margin.

**To measure (D3):** Q5 and the 95th-percentile write time on PostgreSQL with 11 million rows; the same Q5 on DuckDB; the 7-day copy time; running the copy twice and comparing counts.
