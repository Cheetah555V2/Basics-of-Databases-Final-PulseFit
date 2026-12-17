# D3 performance: EXPLAIN ANALYZE before and after indexes

Data: `check_in` grown to 10,962,158 rows (one year at 30,000 a day, D1 5.1) by `perf/D3_4_scale_check_in.sql`,
100,000 members and cards (D1 5.1). Local PostgreSQL 17, default settings (shared_buffers 128 MB),
one worker (`max_parallel_workers_per_gather = 0`), JIT off, test program on the same machine.
Run 2 is warm. Full plans: `D3_results_none.txt`, `D3_results_schema.txt`, `D3_results_proposed.txt`. Rerun with `perf/D3_run_perf.sh`.

| Query | Stage | Index used | Run 1 | Run 2 (warm) |
|---|---|---|---|---|
| Q5 peak hours (28 days = 789,376 rows) | A. none (pk and unique only) | Seq Scan, 102,000 pages | 3,024 ms | 2,964 ms |
| | B. D2_1_schema.sql: `(swiped_at)` | Index Scan, 767,000 buffers | 651 ms | 624 ms |
| | C. proposed: partial covering `(swiped_at) INCLUDE (location_id) WHERE result='allowed'` | Index Only Scan, 25,600 buffers | 467 ms | 424 ms |
| Q2 one member, last 30 days (112 swipes) | A. none | Seq Scan of all 10.5 M rows | 2,087 ms | 2,167 ms |
| | B. D2_1_schema.sql: `(card_id, swiped_at)` | Index Scan, 117 buffers | 1.25 ms | 0.19 ms |
| | C. proposed (same index) | same | 0.75 ms | 0.45 ms |

Index sizes: `(swiped_at)` 219 MB, `(card_id, swiped_at)` 330 MB, partial covering 316 MB; pkey 235 MB, unique reader_event_id 438 MB; table about 1.47 GB with pk and unique.

What this shows
- Q2 (the app screen, target 500 ms): the `(card_id, swiped_at)` index in D2_1_schema.sql is essential. Without it, a member's 30 days costs a scan of the whole table (2.1 s); with it, 112 rows in under 2 ms. Gain: about 1,000 to 10,000 times.
- Q5 (weekly analytics, target 10 s): even with no index, 11 M rows answer in 3 s, so the D1 target is met by plain PostgreSQL. The index gives 4.7x (B) and 7x (C). C reads 30 times fewer buffers than B because it is index-only (the table is not touched), but it only works while the table is vacuumed (visibility map).
- This is data for ADR-1: Q5 on 11 M check-ins takes 0.4 to 3 s on PostgreSQL alone. That is the first revisit trigger ("under 10 s"). What is still unmeasured: check-in write time (p95) while Q5 runs, and the same question on DuckDB.

Trade-offs
- Every index is paid on every swipe (10 per second at peak) and by storage: B adds 549 MB, C replaces `(swiped_at)` by a 316 MB partial index (it only holds allowed swipes). Insert cost was not measured.
- `(swiped_at)` alone, as in D2_1_schema.sql, still helps other date-range reports (denied swipes, retention delete); C does not cover them.
- Q5 here counts allowed swipes only, so C is shaped for exactly that query. A new report over denied swipes would fall back to a scan.

Limits of this test
- Rows were loaded in time order, so `swiped_at` is perfectly correlated with the table order; a table with many late swipes (D1: readers can be offline) would make B slower.
- The 98,000 added members have no bookings, so the booking half of Q2 returned 0 rows (it uses `booking(member_id)` and is small).
- Single machine, no concurrent writes, default memory settings.
