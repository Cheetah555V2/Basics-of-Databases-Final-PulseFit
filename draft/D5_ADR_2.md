# ADR-2: Make the last place and the class pack safe with one conditional UPDATE in PostgreSQL

Status: DRAFT for Checkpoint 2 (15 Dec), updated 16 Dec for row level security. Measured on a local PostgreSQL 16 with the project's schema, seed and `D2_3_rls.sql`; not yet repeated on the hosted database.

## Context

The critical write: the last place in a class goes to exactly one member, and a class pack never goes below zero.

| Item | Number (D1) |
|---|---|
| Booking writes | Peak 50 a second (burst when popular classes open), average 0.08, at most 7,200 a day |
| Response time | Booking under 500 ms at the 95th percentile |
| Class and pack | 30 places (worst case); a pack starts at `class_count` and never goes below 0 |
| Duplicates | One active booking per member per class |

The schema already has `CHECK (booked_count <= capacity)`, `CHECK (classes_left >= 0)` and a unique index on `booking (class_session_id, member_id)`. They are the last defence, but they do not decide how two simultaneous requests are handled.

## Options considered

All stay in PostgreSQL, so one transaction covers the class counter, the pack and the booking row.

1. **Conditional UPDATE** (chosen): `UPDATE class_session SET booked_count = booked_count + 1 WHERE ... AND booked_count < capacity`, then the same for `classes_left > 0` (packs only), then insert the booking; 0 rows changed means full or empty, and the transaction rolls back. Pros: the rule is inside the statement; 3 statements; no retries. Cons: members of one class wait on one row.
2. **`SELECT ... FOR UPDATE`, then check in code.** Pros: easy to read, same safety. Cons: the check lives in application code; 5 statements, more round trips to a hosted database.
3. **SERIALIZABLE with count and retry.** Pros: no hand-made locking. Cons: many retries on one class.
4. **Counter in Redis.** Not built. A second source of truth that can drift; PostgreSQL is not the limit at 50 writes a second.

We also ran a **naive** version (read, decide in code, write back, no lock).

## Measurement

100 members book one 30-place class at once (60 monthly or yearly, 40 with packs), 5 runs per option (3 naive). Local PostgreSQL 16, 2 cores, no network delay.

| Option | Bookings made (30 places) | Retries | 95th percentile | Pack with 1 class, 20 tries | Same booking 10 times |
|---|---|---|---|---|---|
| 1 Conditional UPDATE | 30 | 0 | 112 to 159 ms | 1 booking, pack at 0 | 1 booking |
| 2 SELECT FOR UPDATE | 30 | 0 | 87 to 109 ms | 1 booking, pack at 0 | 1 booking |
| 3 SERIALIZABLE | 30 | about 600 a run | 508 to 572 ms | 1 booking, pack at 0 | 1 booking |
| Naive, no lock | **100** | 0 | 164 to 201 ms | **20 bookings** on a 1-class pack | 1 booking |

- Options 1 and 2 are correct in every run; speed is not the reason to prefer 1. Option 3 is correct but misses the 500 ms target.
- The naive version overbooked in all 3 runs: both transactions read the same old counter and wrote the same new one, so the CHECK never fired. Only the unique index stopped the duplicate booking.
- At 50 attempts a second every option answered in 2 to 5 ms.
- Cancel and book again (option 1): pack back to 3 after cancel, 2 after rebook; 20 rounds of a cancel racing 10 bookings on a full class never gave more than 1 new booking, and `booked_count` always matched the booking rows.
- With row level security (16 Dec) the same three statements run inside `book_class()` and `cancel_booking()`, which find the member from `auth.uid()`. Same test as a logged-in member: 30 bookings in every run, 0 retries, 95th percentile 81 to 201 ms; `D2_4_rls_test.sql` passes, and a full class, an empty pack or another member's booking is refused with its own code (PF001 to PF007) and changes nothing.

## Decision

Use option 1 for every booking, in one transaction, always in this order: `class_session` row, `membership` row (packs only), `booking` row. Cancelling uses the same order and returns the place and the class. Both run as the two functions above, so nothing else changes `booked_count` or `classes_left`. Option 1 beats 2 because the rule sits in the statement (a developer cannot forget it) and needs 3 statements instead of 5; we did not measure round trips on the hosted database. The constraints stay as the last defence, not the method.

Booking again after cancelling (team decision, 15 Dec): the code reuses the old row (`INSERT ... ON CONFLICT DO UPDATE ... WHERE status = 'cancelled'`); a member with an active booking still gets "already booked".

## Consequences

- **Easier:** a full class or empty pack gives a clear answer (PF001 to PF007), not a database error; no retry logic in the application.
- **Harder:** members of one very popular class wait for each other on one row (a few ms each, fine at 50 a second). `booked_count` must stay right: only the two functions change it, but the owner still can, so a daily check (`tests/booking_race/D4_counter_check.sql`) lists classes where it differs from the booking rows; any row is an alert. The lock order (class, then pack) must be kept in every new code path or two transactions can deadlock. The functions run with owner rights and skip row level security: each refuses a non-member (PF005) and sets a fixed `search_path`, so a change to them needs the same review as a policy. The application must show the error codes as "full", "no classes left" and so on. Backups follow ADR-1.
- **Revisit if:** booking passes 500 ms at the 95th percentile or peaks above 50 a second in production; one class's row wait shows up in the 95th percentile (consider a queue or waiting list, out of scope in D1); a booking must use more than one pack or counter.

**To measure before the defence:** repeat the 100-at-once and cancel/rebook tests on the hosted database (`python3 D4_run.py 5 F`; needs a role that can `SET ROLE authenticated`); run the counter check on the seed data and after the tests. Test programs and run instructions: `tests/booking_race/`.
