# ADR-2: Make the last place and the class pack safe with one conditional UPDATE in PostgreSQL

Status: DRAFT for Checkpoint 2 (15 Dec), updated 16 Dec for row level security. Measured on a local PostgreSQL 16 with the project's `D2_1_schema.sql`, `D3_1_seed.sql` and `D2_3_rls.sql`; not yet repeated on the hosted database (see "To measure").

## Context

The critical write in the brief: the last place in a class goes to exactly one member, and a class pack never goes below zero. Numbers from D1 and the S12 workshop (Step 1):

| Item | Number | Assumption |
|---|---|---|
| Booking writes | Peak 50 per second, average 0.08 per second, at most 7,200 per day | 240 classes a day with 30 places each, every place filled. 50 per second is the burst when popular classes open |
| Response time | Booking under 500 ms (95th percentile) | D1, section 5.2 |
| Class size | 30 places (worst case) | D1 assumption |
| Class pack | Starts with `class_count` classes, never below 0 | D1, rule 4 |
| Duplicates | One active booking per member per class | D1, section 6 |
| Data we can lose | 5 minutes (see ADR-1) | Not about correctness: a lost booking is a different problem from a double one |

What the schema already has: `class_session.booked_count` with `CHECK (booked_count <= capacity)`, `membership.classes_left` with `CHECK (classes_left >= 0)`, and a unique index on `booking (class_session_id, member_id)`. These are the last line of defence. They do not decide how two members who ask at the same moment are handled, and a CHECK only helps if the counter it guards is itself updated correctly (shown below).

## Options considered

All four options stay in PostgreSQL, because one transaction can cover the class counter, the pack and the booking row.

1. **Conditional UPDATE** (chosen). In one transaction: `UPDATE class_session SET booked_count = booked_count + 1 WHERE class_session_id = $1 AND booked_count < capacity`; then `UPDATE membership SET classes_left = classes_left - 1 WHERE membership_id = $2 AND classes_left > 0` (packs only); then insert the booking. If an UPDATE changes 0 rows, the class is full or the pack is empty, and the transaction rolls back.
   Pros: the rule is inside the statement, so application code cannot skip it; 3 statements; no retries.
   Cons: members booking the same class wait for each other on one row.
2. **`SELECT ... FOR UPDATE`, then check in code.** Lock the class row and the pack row, read, decide in the application, write.
   Pros: easy to read; same safety as option 1.
   Cons: the check lives in application code; 5 statements, so more round trips to a hosted database.
3. **SERIALIZABLE isolation with a count and retry.** Count the bookings, insert, let PostgreSQL abort conflicting transactions, retry.
   Pros: no hand-made locking.
   Cons: retries when many members hit one class; see the measurement below.
4. **A counter in Redis in front of PostgreSQL.** Not built or measured. It adds a second source of truth that can drift from the booking table, and at 50 writes per second PostgreSQL is not the limit, so we left it out.

We also ran a **naive version** (read the counter, decide in code, write back, no lock) to see what the constraints alone give.

## Measurement

Test: 100 members try to book one 30-place class at the same moment (60 with monthly or yearly memberships, 40 with class packs), 5 runs per option (3 for the naive version). Then: one member with 1 class left tries 20 different classes at once; one member sends the same booking 10 times at once; and 150 attempts arrive at 50 per second on one 30-place class. Local PostgreSQL 16, 2 CPU cores, the test program on the same machine, no network delay.

| Option | Bookings made in a 30-place class (every run) | Retries | 95th percentile, 100 at once | Pack with 1 class left, 20 tries | Same booking 10 times | 95th percentile at 50 per second |
|---|---|---|---|---|---|---|
| 1 Conditional UPDATE | 30 | 0 | 112 to 159 ms | 1 booking, pack at 0 | 1 booking | 2 to 3 ms |
| 2 SELECT FOR UPDATE | 30 | 0 | 87 to 109 ms | 1 booking, pack at 0 | 1 booking | 2 to 3 ms |
| 3 SERIALIZABLE and retry | 30 | 3,067 in 5 runs (about 600 per run) | 508 to 572 ms | 1 booking, pack at 0 (92 retries) | 1 booking (41 retries) | 3 ms |
| Naive, no lock | **100** (3 runs of 3) | 0 | 164 to 201 ms | **20 bookings** on a 1-class pack | 1 booking | 5 ms |

What this shows:
- Options 1 and 2 are both correct in every run. Option 1 was a little slower than option 2 here (the difference is small and the test is not a precise benchmark), so speed is not the reason to choose option 1.
- Option 3 is also correct, but a burst on one class costs about 600 retries and its 95th percentile passes the 500 ms target (508 to 572 ms).
- Cancel and book again (option 1, local test): a member with a 3-class pack books, cancels (pack back to 3), then sends the booking 10 times at once: 1 succeeds, 9 are refused as already booked, the pack ends at 2. On a full class, one member cancels while 10 others try to book at once, 20 rounds: never more than 1 new booking, and `booked_count` always equals the number of counted bookings.
- The naive version put 100 members into a 30-place class in all 3 runs. The CHECK on `booked_count` did not stop it, because two transactions both read the same old number and both wrote the same new number, so the counter ended at 1 while 100 bookings existed. The pack went from 1 class to 20 used classes the same way. Only the unique index stopped the duplicate booking.
- At the real peak rate (50 per second) every option answered in a few milliseconds. The 100-at-once burst is much harsher than the target in D1.

### Repeat through the booking function with row level security (16 Dec)

After row level security was added (D1 section 5.4), a member has no right to change `class_session` or `membership`, so option 1 now runs inside two functions that belong to the table owner: `book_class(class_session_id, membership_id)` and `cancel_booking(booking_id)` (in `D2_3_rls.sql`). The function finds the member from the login (`auth.uid()`), so a member cannot book for someone else or use someone else's pack. The three statements are the same. Same test as above, as a logged-in member (`python3 D4_run.py 5 F`, results in `tests/booking_race/D4_results_16dec_rls.jsonl`):

| Test | Result |
|---|---|
| 100 members at once, 30 places, 5 runs | 30 bookings every run, 0 retries, 95th percentile 81 to 201 ms (the slowest was the first run) |
| One member, pack with 1 class, 20 classes at once, 5 runs | 1 booking, pack at 0 every run |
| Same booking sent 10 times at once, 5 runs | 1 booking, 9 refused as already booked |
| 150 attempts at 50 per second, 2 runs | 30 bookings, 95th percentile 2 ms |
| `D4_cancel_rebook.py` with `PF_VARIANT=F` | Pack back to 3 after cancel and 2 after rebook; 1 free place and 6 attempts gave 1 booking; 20 rounds of a cancel racing 10 bookings on a full class gave 0 bad rounds and 0 counter mismatches |
| `tests/rls/D2_4_rls_test.sql` | 46 checks pass (D2_rls_test_results_16dec.txt), including: a full class, an empty pack, a second booking, another member's pack and another member's booking are all refused with their own error code (PF001 to PF006) and change nothing |

The function adds no visible cost in this test (same range as option 1 before). Each refusal raises an error, which rolls back the whole call, so a refused booking cannot leave the counter or the pack changed.

## Decision

Use option 1 for every booking, in one transaction, always in this order: the `class_session` row, then the `membership` row (class packs only), then the `booking` row. Cancelling uses the same order and gives the class back to the pack and the place back to the class. Both run as the two functions above, so no member and no application code changes `booked_count` or `classes_left` any other way.

Why option 1 over option 2: both are correct and fast enough in our test. Option 1 keeps the rule in the SQL statement (a developer cannot forget the check), and uses 3 statements instead of 5. We did not measure round trips on the hosted database.

The constraints stay as the last line of defence, not as the method:
- `session_not_overbooked` and `classes_left >= 0` stop a bug from storing a wrong number.
- The unique index on `(class_session_id, member_id)` stops a second active booking of the same class.

Booking again after cancelling (D1 does not say; the team decided on 15 Dec): the same member can book the class again. Because of the unique index on `(class_session_id, member_id)`, the code reuses the old row (`INSERT ... ON CONFLICT DO UPDATE ... WHERE status = 'cancelled'`), and a member with an active booking still gets "already booked".

## Consequences

Easier:
- A full class or an empty pack gives a clear answer ("full", "no classes left") instead of a database error.
- No retry logic in the application.

Harder (downsides we accept):
- Members booking the same class wait for each other on one row. Each holds the lock for a few milliseconds, so 50 per second is fine, but a single very popular class is a hot row.
- `booked_count` is a counter that every code path must keep right (book, cancel). Now only the two functions may change it: members and managers have no column right on it. The owner (and anyone who gets its rights) still can, and the CHECK will not notice a count that is too low. Operations: a daily check query lists every class where `booked_count` differs from the number of counted bookings or is above `capacity`; any row returned is an alert. The team member on duty fixes the counter from the booking table.
- The lock order (class, then pack) must be kept in every new code path, or two transactions can deadlock.
- The functions run with the owner's rights and so skip row level security. They are the only place where that matters: each starts by finding the member from the login and refuses everyone else (PF005), and each sets a fixed `search_path`. A change to them needs the same review as a change to a policy.
- The functions give clear errors (PF001 to PF007) that the application must show as "full", "no classes left" and so on, not as a crash.
- Backups and recovery for this data are described in ADR-1 (5-minute RPO).

Revisit this decision if:
- The 95th percentile of booking passes 500 ms in production, or peak bookings stay above 50 per second.
- One class receives so many bookings at once that waiting on its row shows up in the 95th percentile (then consider a queue or a waiting list, which D1 puts out of scope).
- A booking must use more than one pack or more than one counter (a larger rule means a longer lock chain; reconsider the design).

## To measure before the defence

| What | Why |
|---|---|
| Repeat the 100-at-once test on the hosted database (Supabase), with `python3 D4_run.py 5 F` | Our numbers are from a local database with no network delay. The test needs a role that can `SET ROLE authenticated` (the `postgres` user on Supabase can) |
| Repeat the cancel and book-again tests on the hosted database | Local result only so far; payments and refunds are out of scope, but pack give-back must stay correct |
| Run the daily counter check query on the seed data and after the tests | Proves the alert works |

The test programs are in `tests/booking_race/` (`D4_race.py`, `D4_run.py` and `D4_cancel_rebook.py`; needs `psycopg2`). Run them only on a test copy: they create and delete short test classes (5 minutes long, tomorrow after midnight, Dubai time) and change then restore `classes_left`. Set `PF_DSN` to your database, then run `python3 D4_run.py 5 A,B,C,N`, then `python3 D4_cancel_rebook.py`. For the version with row level security, apply `D2_3_rls.sql` and `D3_2_seed_rls_demo.sql` first, then run `python3 D4_run.py 5 F` and `PF_VARIANT=F python3 D4_cancel_rebook.py`; the test gives every member without a login a made-up one, so use a test copy.

The daily counter check (any row returned is an alert):

```sql
SELECT s.class_session_id, s.booked_count, s.capacity, count(b.*) AS real_bookings
FROM pulsefit.class_session s
LEFT JOIN pulsefit.booking b
  ON b.class_session_id = s.class_session_id AND b.status IN ('booked', 'attended', 'no_show')
GROUP BY s.class_session_id
HAVING s.booked_count <> count(b.*) OR s.booked_count > s.capacity;
```
