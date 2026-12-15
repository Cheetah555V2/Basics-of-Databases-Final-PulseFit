# ADR-1: Keep live data in PostgreSQL, copy door check-ins into DuckDB for weekly analytics

Status: DRAFT for Checkpoint 2 (15 Dec). Items marked TODO need numbers from D3.

## Context

PulseFit has 8 gyms in Dubai. Numbers from D1:

| Item | Number |
|---|---|
| Door check-ins | 30,000 per day, about 210,000 per week, about 11 million per year |
| Check-in size | about 100 bytes per row, about 1 GB per year before indexes |
| Check-in writes | peak 10 per second (door decision under 300 ms) |
| Booking writes | peak 50 per second (under 500 ms) |
| Weekly analytics | a few users, under 10 seconds, data at most 24 hours old |
| History | raw check-ins kept 2 years in PostgreSQL |
| Privacy | analytics files hold no names or card numbers |

Two facts shape the decision. First, readers store swipes when the database is unreachable and send them later, so a row can reach the database days after its `swiped_at`. A resent swipe must not be counted twice (`reader_event_id`, unique). Second, management wants weekly analytics on check-ins, but the door and the booking transaction must never wait for a report.

## Options considered

1. **PostgreSQL only.** Run the analytics on `check_in` with the index on `swiped_at`.
   Pros: one system, always fresh, nothing to copy or monitor. 210,000 rows a week is small for PostgreSQL, so this is likely fast enough today.
   Cons: reports scan the same server that takes door swipes and bookings; a scan over years of history will be slow on a row store. TODO: measure Q5 on 11 million rows.
2. **PostgreSQL with a summary table** (check-ins counted per location, day and hour, refreshed every night).
   Pros: tiny, simple, fast, no second system.
   Cons: answers only the questions we thought of in advance; any new question needs a new summary and a rebuild from raw rows.
3. **DuckDB reading PostgreSQL live** (attach the database, no copy).
   Pros: always fresh, no job.
   Cons: DuckDB reads the tables from PostgreSQL at query time, so every report loads the live server again. This gives no isolation, which is the reason to add a second system.
4. **DuckDB with a copy** (chosen, see below).
   Pros: reports never touch the live server after the copy; columnar storage suits scans and group-by; history can be kept longer than the 2 years in PostgreSQL; the copy can leave out personal data by design.
   Cons: a second system, a nightly job, data up to 24 hours old.

## Decision

PostgreSQL stays the single source of truth, in 3NF, with every business rule enforced there. DuckDB holds a read-only analytics copy of check-ins in a wide table `check_in_wide` (one row per swipe, with location name, Dubai date and hour already filled in), kept in a DuckDB file.

Every night a job attaches PostgreSQL in read-only mode, reads the last 7 days of `check_in`, and inserts only the rows whose `reader_event_id` is not yet in `check_in_wide`. The table has no names and no card numbers.

Why these choices:
- **Compare on `reader_event_id`, not "id greater than the last one".** Ids are handed out at insert but become visible at commit, possibly in another order, so a "greater than the highest id" rule can skip a row for good. Asking "is this row already loaded?" cannot skip a late row, and running the job twice adds nothing.
- **A 7-day window.** Late swipes arrive after their date. Seven days covers a reader that is offline for a few days and costs about 210,000 rows read per night (TODO: time it).
- **`reader_event_id` is a uuid.** Readers create it themselves, offline, without asking the database, and two readers cannot clash. It also does not depend on how PostgreSQL numbers its rows.
- **Wide table in DuckDB.** The copy is never edited by hand, so repeating the location name on every row cannot create conflicting values; the next copy replaces it.

We chose option 4 over option 1 mainly for isolation and long history, not because PostgreSQL cannot do the job at today's volume. If the measurement below shows that PostgreSQL alone is fast enough and reports do not slow the door, option 1 or 2 is the simpler choice, and we will say so at the defence.

## Consequences

Easier:
- Weekly reports (Q5 and similar) run without touching the live database.
- History can outlive the 2-year limit in PostgreSQL; the copy holds no personal data.

Harder:
- One more thing to run: the nightly job must be monitored. After each run, compare the count of rows per day in PostgreSQL and in DuckDB; a difference is an alert.
- Reports are up to 24 hours old (accepted in D1).
- A swipe that arrives more than 7 days late is not copied by the normal job. The daily count comparison will show it.
- DuckDB allows one writer at a time; only the nightly job writes.

Revisit this decision if:
- TODO: Q5 on PostgreSQL with 11 million rows already meets the 10 second target and does not slow check-in writes. Then drop DuckDB.
- Readers can be offline for more than 7 days (widen the window).
- Management wants fresher than 24-hour data (then the copy must run more often, or analytics must read PostgreSQL).

## To measure before the defence (D3)

| What | Why |
|---|---|
| Q5 time on PostgreSQL with 11 million check-ins | Is option 1 enough? |
| The same question on DuckDB with the same rows | Is the gain real? |
| Time of the nightly copy for 7 days of rows | Is a 7-day window cheap? |
| Run the copy twice and compare row counts with PostgreSQL | Is it safe to repeat? |
