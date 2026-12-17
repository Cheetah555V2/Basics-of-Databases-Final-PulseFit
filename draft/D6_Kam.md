# D6. AI log

The brief asks for every prompt that shaped the design or a query, what was wrong in the answer, and how we checked it (at least 5 entries, at least one AI mistake found and fixed).

How to read this file
- This file holds Kam's entries (1 to 4), from the 17 Dec session with Claude Code. The prompts are the ones typed in that session (shortened); what was wrong and how it was checked is from the same session.
- **Entries from the other team member: waiting for them to add their own.** The brief needs at least 5 entries in total, so this file is not complete until they are added (see the placeholder section at the end).
- "Checked" says what we ran or compared. Where we only reasoned, it says so.

| # | Area | AI mistake found? |
|---|---|---|
| 1 | Review of the whole repo against the brief | Partly: one claim confirmed by running, one hedged claim confirmed |
| 2 | Load test for EXPLAIN ANALYZE | Yes, fixed |
| 3 | Extra column `pay_at` | Yes, removed |
| 4 | Renaming files in the documents | Yes, corrected |
| 5 and later | Other team member | Waiting for them to add their entries |

---

## 1. Review of the whole repository against the brief (17 Dec)

- **Prompt:** "Read FINAL_PROJECT_brief.pdf and then sanity check all the result in this repo, such as potential question that we didn't think about or a hole in our design. List us the problems or questions."
- **What the AI answered:** a list of missing deliverables and design holes. The most important claim: monthly partitions of `check_in` do not work with `reader_event_id UNIQUE`.
- **What needed checking:** the AI had read the files, not run them. Two claims were checked by running:
  - Partitioning: on a scratch PostgreSQL 17, `CREATE TABLE ... PARTITION BY RANGE (swiped_at)` with a unique `reader_event_id` failed with "unique constraint on partitioned table must include all partitioning columns". The claim was right.
  - Everything runs: `schema.sql`, `seed.sql` and all 9 check queries ran on an empty database with 0 problems.
- **A claim the AI hedged and we checked:** `ref: >?` in the DBML "may not be valid". After the fix to `ref: >`, dbdiagram.io rendered the file and produced the new `D2_ERD.png`.
- **Not fixed yet (still on the list):** D7 slides, ADR length, DuckDB measurement, the no-show job, the door decision function.

## 2. Load test for EXPLAIN ANALYZE (17 Dec)

- **Prompt:** "Start D3 EXPLAIN".
- **What the AI did wrong, twice:**
  1. It started the 11-million-row load, then "restarted" it with a changed script; the command to stop the first load (`pkill`) does not exist in Git Bash on Windows, so **two loads ran at once**. Seen in `pg_stat_activity` (two active inserts); one was terminated, then deleting the half-loaded rows was too slow, so the scratch database was dropped and rebuilt from `schema.sql` and `seed.sql`.
  2. The first script used the seed's 2,300 cards, which puts about 5,000 swipes on each card (D1 assumes about 110 per member a year). That would have made Q2 look far slower than it is. The script now adds 98,000 members and cards first (`perf/D3_4_scale_check_in.sql`).
- **How we checked:** final row count 10,962,158 (about one year at 30,000 a day) and Q2 for member 5000 returned 112 rows, matching the expected 110. Plans: `perf/D3_results_none.txt`, `D3_results_schema.txt`, `D3_results_proposed.txt`; summary in `perf/D3_RESULTS.md`.
- **Result kept:** Q5 3.0 s without an index, 0.6 s with `(swiped_at)`, 0.4 s with the partial covering index; Q2 2.1 s without and under 2 ms with `(card_id, swiped_at)`.

## 3. The extra column `pay_at` (17 Dec)

- **Prompt:** "Fix all three" (after the AI listed that `migrations/001` adds `membership.pay_at` but `schema.sql` did not have it).
- **What the AI did:** it added `pay_at` to `schema.sql`, the DBML and the grants, to make a new install equal to a migrated one.
- **What was wrong:** nothing in D1 or the 8 queries uses `pay_at`; the AI answered a consistency problem by adding a column nobody asked for. The user asked why migrations belonged in the schema at all, and the AI agreed it did not.
- **How we checked:** searched all files for uses of `pay_at` (only the migration and the lines the AI had just added). After removing it, the whole chain was run again on an empty database: schema, seed, RLS, migration 002, RLS test ("ALL RLS CHECKS PASSED") and the 9 check queries (0 problems).
- **Fix:** `pay_at` and `migrations/001` removed in commit `e13890d`.

## 4. File names in the documents after the rename (17 Dec)

- **Prompt:** "Fix the old file names left in the documents".
- **What the AI said before:** that ADR-2 still referred to `rls.sql` and `tests/booking_race/`.
- **What was wrong:** the claim was made from the merge conflict, without looking. A search of all documents showed a teammate had already renamed almost every reference.
- **How we checked:** searched `draft/`, `perf/`, `tests/` and the SQL files for the old names, after removing the new names from the text so they could not hide a match.
- **Fix:** only one real error was left, in ADR-2: "44 checks pass", while the saved result has 46 PASS lines. Changed to 46 (commit `a7a91d1`).

---

## 5. pgbench options and a wrong check count in the slides (17 Dec)

- **Prompt:** "Rerun the D4 booking race test on the current schema, without installing anything new" and "Check that the slides are correct and complete".
- **What the AI said before:** (a) it wrote the pgbench script with `--continue-on-error`, so refused bookings would not stop a client; (b) it counted "47 checks" for the RLS tests and the slides used that number.
- **What was wrong:** (a) pgbench 17 has no such option, and the setup script failed when run a second time (the trainer exclusion constraint rejected the class that already existed). The first two-session script also failed with `permission denied for table race_session`. (b) The 47 included the summary line "ALL RLS CHECKS PASSED"; the saved result has 46 PASS lines.
- **How we checked:** ran every script and read the errors; counted PASS lines in the result file; compared each slide with the repo files.
- **Fix:** a wrapper function `race_try()` logs each refused booking, the setup deletes the earlier test class first, and the session scripts read their ids before switching role. Final runs: 5 of 5 gave 30 booked and 70 refused, one pack with 1 class left gave 1 booking in 5 of 5 runs. Slide 11 now says 46 (commits `b0b4400` and the slide edit).

---

## Entries from the other team member (6 and later)

Waiting for the other team member to add their entries. Use the same format as entries 1 to 4: the real prompt, what the AI answered, what was wrong, how it was checked, the fix. Please include the real prompt text and name the files or commits that show the check. Do not add an entry you cannot back with a file, a test or a commit.
