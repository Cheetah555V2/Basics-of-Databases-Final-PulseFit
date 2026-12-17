# ADR-1: Keep live data in PostgreSQL, copy door check-ins into DuckDB for weekly analytics

Status: DRAFT for Checkpoint 2 (15 Dec). Context numbers come from D1 and the S12 workshop (Step 1). Items marked TODO need measurements from D3 (two left).

## Context

PulseFit has 8 gyms in Dubai. Numbers from D1, with our assumptions written next to them:

| Item | Number | Assumption |
|---|---|---|
| Rows per day in the main event table (`check_in`) | 30,000, about 210,000 per week, about 11 million per year | Given in the brief; counted as entries. Bookings: at most 7,200 per day, about 2.6 million per year |
| Peak writes per second | Check-in: 10. Booking: 50 | Busiest hour holds 25% of the day (7,500 swipes, about 2 per second), allowed 5 times that. Booking 50 is the burst when popular classes open; the daily average is 0.08 per second |
| Peak reads per second of the hottest query | About 10 (door decision: card, membership, pack) | One lookup per swipe, so it follows the check-in peak. All reads together: peak 50, average about 1 per second |
| Size after one year | Check-ins about 4.4 GB; bookings about 1.0 GB; total about 5.4 GB | Rows x about 200 bytes x 2 for indexes: 10.95 million x 200 x 2 = 4.4 GB; 2.63 million x 200 x 2 = 1.0 GB |
| Report freshness | Door, pack balance, booking: immediate. Free-places list: 5 seconds. Expiry and churn: 1 day. Weekly check-in analytics: 24 hours | From D1, section 5.3 |
| Database down for 10 minutes | Staff admit members by hand; readers keep the swipes and send them later; bookings fail with an error and are retried | Readers hold about 1,250 swipes in the busiest hour (2.08 per second x 600 s), about 210 on an average one; about 50 booking attempts at the average rate |
| RPO (data we can afford to lose in a crash) | 5 minutes for live data; 24 hours for the DuckDB copy | Our choice, not given in D1. 5 minutes loses about 25 bookings at the average rate, or about 625 swipes at the peak rate; readers can resend recent swipes and `reader_event_id` prevents double counting. The DuckDB copy is rebuilt from PostgreSQL |
| Other limits from D1 | Weekly analytics: a few users, under 10 seconds. History: raw check-ins kept 2 years in PostgreSQL. Privacy: analytics files hold no names, phone, email or card numbers; person_key (HMAC of the member id) is kept; the file is opened by head office only | |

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
   Pros: reports never touch the live server after the copy; columnar storage suits scans and group-by; history can be kept longer than the 2 years in PostgreSQL; the copy can leave out names and contact details by design.
   Cons: a second system, a nightly job, data up to 24 hours old.

## Decision

PostgreSQL stays the single source of truth, in 3NF, with every business rule enforced there. DuckDB holds a read-only analytics copy of check-ins in a wide table `check_in_wide` (one row per swipe, with location name, Dubai date and hour already filled in), kept in a DuckDB file.

Every night a job attaches PostgreSQL in read-only mode, reads the last 7 days of the view `check_in_for_job` (the rows of `check_in` with `person_key`), and inserts only the rows whose `reader_event_id` is not yet in `check_in_wide`. The table has no names, phone, email or card numbers, but it keeps `person_key` so that management can count how many different people check in, and how many times a week. `person_key` is an HMAC of `member_id`: a card replaced in the middle of a week keeps the same key, and without the secret the key cannot be turned back into a member. The job connects as the database role `analytics_job` (`D2_3_rls.sql`), which can read only the view `check_in_for_job` and the location name: it has no right on `check_in`, `card` or `member`, so even a bug cannot copy a name, phone number or card number into the DuckDB file. The secret is set by the job for its session and is not stored in the database or in the DuckDB file; if it is missing, the view fails. The DuckDB file is opened by head office only.

Why these choices:
- **Compare on `reader_event_id`, not "id greater than the last one".** Ids are handed out at insert but become visible at commit, possibly in another order, so a "greater than the highest id" rule can skip a row for good. Asking "is this row already loaded?" cannot skip a late row, and running the job twice adds nothing.
- **A 7-day window.** Late swipes arrive after their date. Seven days covers a reader that is offline for a few days and costs about 210,000 rows read per night (TODO: time it).
- **`reader_event_id` is a uuid.** Readers create it themselves, offline, without asking the database, and two readers cannot clash. It also does not depend on how PostgreSQL numbers its rows.
- **Wide table in DuckDB.** The copy is never edited by hand, so repeating the location name on every row cannot create conflicting values; the next copy replaces it.

We chose option 4 over option 1 mainly for isolation and long history, not because PostgreSQL cannot do the job at today's volume. If the measurement below shows that PostgreSQL alone is fast enough and reports do not slow the door, option 1 or 2 is the simpler choice, and we will say so at the defence.

**Not yet tested.** Two things we believe but have not measured: (1) that running reports on PostgreSQL would slow door swipes and bookings, which is the main reason for the copy, and (2) that DuckDB answers Q5 faster than PostgreSQL. Until D3 measures both (see the table at the end), this choice rests on isolation and long history, which follow from the design, not on speed. A PostgreSQL read replica would also keep reports away from the live server; we have not compared it.

## Consequences

Easier:
- Weekly reports (Q5 and similar) run without touching the live database.
- History can outlive the 2-year limit in PostgreSQL; the copy holds no names, contact details or card numbers, only `person_key`.

Harder:
- One more thing to run: the nightly job must be monitored. After each run, compare the count of rows per day in PostgreSQL and in DuckDB; a difference is an alert. The team member on duty fixes a failed job and re-runs it; re-running is safe because rows are matched on `reader_event_id`.
- Backups: the 5-minute RPO needs point-in-time recovery on the managed PostgreSQL (the provider states about 2 minutes in the worst case). Daily backups alone would risk a whole day: up to 7,200 bookings and 30,000 check-ins. A restore test must be done before go-live. The DuckDB file is not backed up; it is rebuilt from PostgreSQL.
- Reports are up to 24 hours old (accepted in D1).
- A swipe that arrives more than 7 days late is not copied by the normal job. The daily count comparison will show it.
- DuckDB allows one writer at a time; only the nightly job writes.
- The copy keeps `person_key`, so it is pseudonymous, not anonymous. The file has no row-level security: only head office may open it, set by where it is stored, and this is not checked by the database. Whoever holds the file and the secret can link a key to a member by trying member ids, and a leaked or changed secret breaks the link with older history. Counting by membership plan needs `plan_id` added to the view; not built. Questions about the cards themselves (how often they are blocked) are not answerable from the copy, and the `card` table keeps no block date or reason. A retention rule for the file (how long history stays) is not decided.

Revisit this decision if:
- Our measurement (table below) shows that PostgreSQL alone is enough: Q5 on 11 million check-ins finishes in under 10 seconds (the D1 target), and while it runs, check-in writes at 10 per second still stay under 300 ms at the 95th percentile. Then drop DuckDB and use option 1, or option 2 if only the busiest hours matter.
- Readers can be offline for more than 7 days (widen the window).
- Management wants fresher than 24-hour data (then the copy must run more often, or analytics must read PostgreSQL).
- Check-in writes stay above 10 per second, or the database grows past the 5.4 GB estimate by a clear margin (then plan monthly partitions or a bigger instance).

## To measure before the defence (D3)

| What | Why |
|---|---|
| Q5 time on PostgreSQL with 11 million check-ins, and check-in write time (95th percentile) while it runs | Is option 1 enough? Tests the first revisit trigger: under 10 s and under 300 ms |
| The same question on DuckDB with the same rows | Is the gain real? |
| Time of the nightly copy for 7 days of rows | Is a 7-day window cheap? |
| Run the copy twice and compare row counts with PostgreSQL | Is it safe to repeat? |

## Decision list (S12 Step 2)

Every place where we chose something. ADR-1 is the twist (this file); ADR-2 is the critical write (`D5_ADR_2.md`). The rest are short decisions with their reason.

| # | Decision | What we chose | Why (number) | Where |
|---|---|---|---|---|
| 1 | Where the twist lives | PostgreSQL stays the source of truth; check-ins are copied every night into DuckDB for weekly analytics | 210,000 check-ins a week must not slow the door (peak 10 writes per second, under 300 ms). Not yet measured: see "To measure" | ADR-1 |
| 2 | How the critical write is made safe | One conditional UPDATE per booking in one transaction (class, then pack, then booking), with CHECK constraints and a unique index as the last defence | 100 members at once on a 30-place class gave exactly 30 bookings in 5 of 5 runs; without a lock it gave 100 | ADR-2 |
| 3 | Managed or self-hosted | Managed PostgreSQL (Supabase for the project) | A team of students has nobody to run backups or upgrades; a 5-minute RPO needs point-in-time recovery, which the managed service sells. The Free plan used for the project has no backups, so the project is not at the RPO of the real design | Not a separate ADR; RPO in ADR-1 context |
| 4 | What we cache | Nothing | All reads together average about 1 per second (peak 50), and PostgreSQL answers the free-places list well inside the 5 seconds D1 allows; a cache would add a second copy that can be wrong | Not a separate ADR |
| 5 | What we keep and delete | Raw check-ins 2 years in PostgreSQL; the DuckDB copy (no names or contact details) longer. Monthly partitions: not decided | About 4.4 GB of check-ins a year with indexes, so the table stays small enough for now; revisit partitions if size passes the 5.4 GB estimate by a clear margin (trigger in ADR-1) | ADR-1 |
| 6 | Who may see and change what | Row level security in PostgreSQL (policies by login), a view for the trainer roster, booking through functions, own roles for the door reader and the nightly job | D1 section 5.4: contact details only for front desk and managers; a member must not change a class counter or a pack. The booking function is ADR-2 | `D2_3_rls.sql`, `tests/rls/D2_4_rls_test.sql` |
