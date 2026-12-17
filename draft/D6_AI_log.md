# D6. AI log

The brief asks for every prompt that shaped the design or a query, what was wrong in the answer, and how we checked it (at least 5 entries, at least one AI mistake found and fixed).

How to read this file
- This file joins the two team logs (`D6_Kam.md` and `D6_Cheetah.md`). Entries 1 to 4 are Kam's, from the 17 Dec session with Claude Code. Entries 5 to 9 and 22 are Suttitat Sansuwan's, from the 17 Dec sessions; entries 10 to 17 are from the 14 Dec session (D1 and D2) and entries 18 to 21 from the 16 Dec session (review of the merged PR 3, D1 fix, business rules in `schema.sql`). The prompts are the ones typed in those sessions (shortened); what was wrong and how it was checked is from the same sessions.
- "Checked" says what we ran, read or compared. Where we only read or reasoned, it says so. Entries 10 to 22 also have a "Checked by Suttitat Sansuwan" line: Suttitat Sansuwan read each AI result, questioned it and decided what to keep. **In the 17 Dec session of entries 5 to 9 the database password was not available, so no SQL was run and those SQL changes are checked by reading only. In the 14 and 16 Dec sessions (entries 10 to 21) the AI ran SQL on a temporary PostgreSQL 17 started in the session's scratch folder, not on the team database.**
- The file names in entries 10 to 21 are the names at that date (for example `schema.sql`, before the rename in entry 22).

| # | Area | By | AI mistake found? |
|---|---|---|---|
| 1 | Review of the whole repo against the brief | Pharadee Wasuree | Partly: one claim confirmed by running, one hedged claim confirmed |
| 2 | Load test for EXPLAIN ANALYZE | Pharadee Wasuree | Yes, fixed |
| 3 | Extra column `pay_at` | Pharadee Wasuree | Yes, removed |
| 4 | Renaming files in the documents | Pharadee Wasuree | Yes, corrected |
| 5 | Review of PR 4 (RLS, staff, booking functions) | Suttitat Sansuwan | None found; findings not run |
| 6 | Door reader with minimum privilege | Suttitat Sansuwan | Yes (a wrong belief in the question corrected); tests written but not run |
| 7 | ADRs to 2 pages | Suttitat Sansuwan | Yes, fixed |
| 8 | Merge conflict in the ADRs | Suttitat Sansuwan | None found; wording not confirmed by the teammate |
| 9 | Staff rows in the D3 seed | Suttitat Sansuwan | None found; not run |
| 10 | D1 numbers: where they came from | Suttitat Sansuwan | Yes (guesses not shown as guesses), fixed |
| 11 | D1 length against the brief | Suttitat Sansuwan | Yes, fixed |
| 12 | Rules the AI invented (2-hour cancel, 90 days) | Suttitat Sansuwan | Yes, removed |
| 13 | D1 sanity check (churn definition) | Suttitat Sansuwan | Yes, fixed |
| 14 | First DBML schema and 3NF | Suttitat Sansuwan | None found; 3NF checked by reasoning only |
| 15 | Review of D2 columns and names | Suttitat Sansuwan | Yes, fixed |
| 16 | Rules missing from `schema.sql` | Suttitat Sansuwan | Yes (incomplete answers), fixed |
| 17 | Summary table, then DuckDB | Suttitat Sansuwan | Yes (table not needed), replaced |
| 18 | Review of the merged PR 3 (D3, D5) | Suttitat Sansuwan | Partly (one count not confirmed a second way) |
| 19 | Problems in D3, D4 and D5 with sources | Suttitat Sansuwan | None found; D4 and D5 problems are still open |
| 20 | D1 aligned with the ADR (DuckDB copy, no Parquet) | Suttitat Sansuwan | None found |
| 21 | Business rules enforced in `schema.sql` | Suttitat Sansuwan | Yes (two slips in the AI's tests), fixed |
| 22 | Renaming all files to `DX_name` | Suttitat Sansuwan | Yes (old names left in two scripts), fixed; nothing run after |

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

## 5. Review of PR 4 (17 Dec)

- **Prompt:** "Can you review the PR?"
- **What the AI answered:** 8 findings. The 2 important ones: front desk can write `member.auth_user_id` on any member (takes over a login); a trainer can mark `attended` or `no_show` on a booking at any time, before the class or again later (`booking_mark` has no time or status check). The 6 smaller ones include: `membership.pay_at` is in a migration but not in `D2_1_schema.sql`; the race test changes `member` rows when imported; the RLS tests use `ASSERT`, which can be switched off.
- **What was wrong:** no wrong finding was found. The AI read the diff and the SQL and Python files, but ran nothing, and did not read the saved perf result files or the drafts in full.
- **How we checked:** Suttitat Sansuwan reviewed the PR by hand first, then checked the result with the AI's review. One finding was confirmed later by the team: `pay_at` and its migration were removed in commit `e13890d` (entry 3). The two important findings are **not fixed and not tested yet**.

## 6. Door reader with minimum privilege (17 Dec)

- **Prompts:** "Can you list every permission of every roles?", "Why door need this much access?", "Give door minimum privilege, where it can still be functional like we expected." Then: "So now, doors can only read cards table in column `card_number` and `status`, and write to table `check_in` right? If yes that means we expect the system to update status of the card automatically, right?"
- **What the AI answered:** the door reader could read 5 tables (all rows, `USING (true)`), so a stolen reader could list every card number, membership and booking. The AI replaced this with no table rights and two functions: `door_check(card_number)` returns true or false, and `record_swipe(card_number, ...)` stores the swipe. The entry rule comes from D1 rule 3.3 (read from the file, not guessed).
- **What was wrong:** the last question rested on a wrong belief (the door reads `card` and writes `check_in`); the AI corrected it: the door has no table access, and nothing updates `card.status` automatically (only front desk does).
- **How we checked:** Suttitat Sansuwan read the SQL file (`D2_3_rls.sql`) to make sure it works as expected. `tests/rls/D2_4_rls_test.sql` section 8 was rewritten (all 10 tables refused, unknown and blocked cards refused, a stored swipe, a resent swipe stored once). **It has not been run**, and `tests/rls/D2_rls_test_results_16dec.txt` still shows the old door checks, so the saved results are out of date until someone runs the test again.
- **Accepted limit:** the reader still says the result and the location of each swipe, so a stolen reader can forge swipes (not read data). Commit `0276af4`.

## 7. ADRs to 2 pages (17 Dec)

- **What the AI did wrong:** it converted the full drafts to PDF without checking the brief. D5 allows 1 to 2 pages; the first PDFs had 4 and 5 pages. The user found it.
- **A second slip the AI caught itself:** in the first render a table cell broke a word ("SERIALIZABL E"); seen on the page image and fixed.
- **Fix:** both ADRs cut to the template (Context, Options considered, Decision, Consequences). The decision list moved to `draft/D5_decision_list.md` and the counter-check query to `tests/booking_race/D4_counter_check.sql`. The closing "To measure" paragraphs were removed.
- **How we checked:** Suttitat Sansuwan checked it by reading the PDF and the `.md` files. The rendered PDF pages were also opened, and both are 2 pages. The key numbers were copied by hand from the long drafts, not compared by a tool, so a typo is possible. Commits `ec1f89a`, `7caef44` (PR 5).

## 8. Merge conflict in the ADRs (17 Dec)

- **Prompt:** "help me solve merge conflict".
- **What the AI answered:** a teammate had changed the ADR text on `Kam` (the analytics copy keeps `person_key`, an HMAC of the member id, read through the view `check_in_for_job`). The AI kept the short versions and carried these changes into them (view, secret, "pseudonymous, not anonymous", the limits), plus "46 checks" in ADR-2.
- **What was wrong:** no mistake was found. The risk is that the teammate's long paragraphs were shortened by the AI, so the wording is the AI's.
- **How we checked:** no conflict markers left; both PDFs regenerated and still 2 pages; GitHub showed PR 5 as mergeable. The teammate has not confirmed the new wording. Commit `46cf040`.

## 9. Staff rows in the D3 seed (17 Dec)

- **Prompt:** "add staff to D3 seed. right now it have 0 staffs."
- **What the AI answered:** added 17 staff to `D3_1_seed.sql` (a front desk and a location manager at each of the 8 gyms, and 1 head office), kept the 4 login ids that `tests/rls` already uses, and removed the duplicate staff insert from `D3_2_seed_rls_demo.sql`. Commit `445bb50`.
- **What was wrong:** no mistake was found. The seed was not run, so the expected `staff` count of 17 in the summary is not confirmed yet.
- **How we checked:** Suttitat Sansuwan read the SQL the AI wrote. Also read by the AI: the role and location CHECK, the location foreign key, unique login ids and the uuid format.

## 10. D1 numbers and where they came from (14 Dec)

- **Prompts:** "Just D1 draft. How did you get number of classes and places? We now only have 8 locations." Then: "Have you read `FINAL_PROJECT_brief.pdf`? If no, read it. Check your numbers, and tell me how did you get it." Then: "Is 100K reasonable here? Since there must be members who has a membership but doesn't goes to gym." and "Are you assuming worst case? If yes then it's ok."
- **What the AI answered:** a D1 draft with volumes: 20 classes per gym a day, 25 places, 75% full (3,000 bookings a day), and 75,000 members from 210,000 check-ins a week at 2.8 visits each.
- **What was wrong:** only the 8 locations and the 30,000 check-ins a day come from the brief. The class numbers were the AI's guesses. The first draft did not show how the read rate was built (the app views were missing), the 2.8 visits was picked to make a round 75,000, and the class numbers were not a worst case, which the user had asked about. The AI had read all 5 pages of the brief before the first answer.
- **How we checked:** the numbers were recalculated with a one-line `awk`: 3,750 check-ins per gym a day; 10,950,000 a year; members at 2, 2.8 and 4 visits a week = 105,000, 75,000 and 52,500; 938 entries per gym in a busiest hour with 25% of the day.
- **Fix:** 100,000 members (75% visit in a week), a worst case of 30 classes per gym with 30 places (7,200 bookings a day, 2.6 million a year), and 60,000 app views. Every figure has a "Working" column in D1 section 5, and the team chose the assumptions.
- **Checked by Suttitat Sansuwan:** Suttitat Sansuwan questioned where each number came from, asked the AI to confirm it had read the brief, judged the 75,000 members too low because some members never visit, and decided on 100,000 members and a worst case for classes.

## 11. D1 length against the brief (14 Dec)

- **Prompt:** "Now, write a full D1 PulseFit requirements."
- **What the AI answered:** a full D1 of 1,273 words in 7 sections.
- **What was wrong:** the brief allows 1 to 2 pages for D1. The AI did not take the user's word for it and printed the Markdown to PDF with headless Edge: 3 pages, still 3 after a smaller font. The cause was that the tables ignored the page font size, because the HTML page had no doctype. The AI found this itself, not the user.
- **How we checked:** the pages were counted in the PDF file and the rendered pages were read.
- **Fix:** table font set to the page font; `D1_requirements.pdf` is 2 pages, and was rebuilt and counted again after every later D1 edit. The page count is for this renderer, so Word or another viewer may differ.
- **Checked by Suttitat Sansuwan:** Suttitat Sansuwan read the delivered D1 PDF, and later reviewed D1 again in entry 13 before it was used.

## 12. Rules the AI invented (14 Dec)

- **Prompts:** "About Business rules number 5. Do we really need it? Is cancelling before class starts is allowed and after isn't not enough?" and, about the 90-day rule, "Where did you get this rule?"
- **What the AI answered:** D1 rule 5 said a cancellation at least 2 hours before the class returns the pack class. Rule 3 said a class pack is valid for 90 days, and the AI had also recommended a one-line check in the schema for the 90 days.
- **What was wrong:** neither rule is in the brief. Both were the AI's assumptions, and the check would have put an invented number into the schema.
- **How we checked:** a search of D1 for "90" showed only rule 3. The schema never had a 90-day check, because `duration_days` is set per plan.
- **Fix:** rule 5 now says a member can cancel only before the class starts. Rule 3 says a class pack is valid for the duration of its plan. The AI told the user the 90 days was its own assumption.
- **Checked by Suttitat Sansuwan:** Suttitat Sansuwan found both rules by reading D1 and questioned them ("Do we really need it?", "Where did you get this rule?"), then approved the simpler wording.

## 13. D1 sanity check (14 Dec)

- **Prompt:** "sanity check D1 again."
- **What the AI answered:** the arithmetic still agreed, and 3 problems in D1 (its own earlier wording).
- **What was wrong:** (1) the churn question counted a member with a monthly membership and a class pack as churned when the pack ended, because the monthly one was not "new"; (2) the Booking data said "time of each change", but rebooking a cancelled class reuses the row and loses the cancel time; (3) rule 2 never said that monthly and yearly memberships open the door.
- **How we checked:** by reading D1 against the schema and thinking through the monthly plus pack case. **Not tested on data yet**: the D3 churn query has to follow the new wording.
- **Fix:** Q6 now says "had no other valid membership then or in the next 30 days"; Booking says "time booked, cancelled and marked (latest only)"; rule 2 adds gym entry. PDF rebuilt, 2 pages.
- **Checked by Suttitat Sansuwan:** Suttitat Sansuwan asked for this second check, read the three problems and approved all three fixes.

## 14. First DBML schema and 3NF (14 Dec)

- **Prompt:** "draft D2 in .dbml, with checks. Make sure that it's in 3NF."
- **What the AI answered:** `D2_schema.dbml` with 10 tables, checks and a note on normal form. The main point: a booking would hold `membership_id` and `member_id`, and `member_id` follows from `membership_id`. The AI made `(class_session_id, member_id)` a unique key and added a composite foreign key `(membership_id, member_id)` to `membership`. That keeps 3NF, because `member_id` is part of a key (not BCNF), and it blocks a double booking. It also kept `booked_count` and `classes_left` on purpose, so CHECKs can stop overbooking and a pack below zero, and wrote both as deliberate redundancy in the note.
- **What was wrong:** no wrong 3NF claim was found, but it rests on the AI's reasoning, because no tool here checks normal form. The AI also could not run a DBML parser: the step was blocked by the permission check, and it did not go around it.
- **How we checked:** the AI wrote a hand-translated SQL copy and ran it on a temporary PostgreSQL 17: 8 bad writes were rejected (overbooking, pack below zero, double booking, someone else's membership, trainer at the same start time, a resent swipe, a pack without a count, a cancelled booking without a time). The `schema.sql` in the repo is the dbdiagram.io export (commit "Add initial schema.sql from dbdiagram.io"); it ran on an empty database with exit code 0 and 10 tables. The AI also opened `D2_ERD.png` and compared it with the 10 tables.
- **Checked by Suttitat Sansuwan:** Suttitat Sansuwan reviewed the DBML line by line (the comments in entry 15), and the diagram and `schema.sql` in the repo come from Suttitat Sansuwan's dbdiagram.io export.

## 15. Review of D2 columns and names (14 Dec)

- **Prompts:** Suttitat Sansuwan's review comments on the DBML: "Shouldn't we use E.164 standard?", "Why there is no check is the email is legit? ... why it can't be text?", "Why not timestamptz?", "Shouldn't we use standard for this? Like NUMBERIC(19,4) with another column for currency_code with CHAR(3)?", "Why we need this indexes?", "Why can't we use `default : now()`?". Then: "Is my changed in D2 reasonable?"
- **What the AI answered:** it accepted and changed the phone (E.164 check), the email (`text`, shape check, lowercase only) and the money columns (`numeric(19,4)` plus `currency_code`, limited to AED). It kept `date` for whole-day memberships and no default on `swiped_at` (offline readers send swipes late), and gave the reasons. For the second prompt it called the changes reasonable, and pointed out two names that did not match the new pattern.
- **What was wrong in the AI's first DBML:** no format check on phone or email, a price with no currency, an index `(member_id, booked_at)` that no query used, and an index `(location_id, swiped_at)` justified only by a report. The names `booking.book_id` and `booking.session_id` did not match `booking_id` and `class_session_id`.
- **How we checked:** the temporary PostgreSQL 17 was run again: 12 bad writes were rejected, including phone `0501234567`, email `c@x`, an upper-case email and currency USD; valid rows with `+971` numbers were accepted. After the rename a search found no `book_id` or `session_id` left.
- **Fix:** both schema files changed; the index became `member_id`, and the check-in indexes became `swiped_at` and `(card_id, swiped_at)`.
- **Checked by Suttitat Sansuwan:** these comments are Suttitat Sansuwan's own review of the AI's DBML. Suttitat Sansuwan also made the type and naming changes and asked the AI to check them.

## 16. Rules missing from `schema.sql` (14 Dec)

- **Prompts:** "Is there a rule that hasn't been added?", "Are there rules that haven't been added to `schema.sql`?", "Is that all the rules?" Then "We should add this one" (`classes_left` at most the plan's `class_count`) and "Yes, add and test".
- **What the AI answered:** each answer gave a longer list than the one before.
- **What was wrong:** the earlier answers were incomplete. Later ones found that two rules were not in D1 at all (a membership valid on the class date, one active card per member), that `classes_left` could exceed `class_count`, that `booked_count` can drift from the real bookings, and that privacy is not enforced by the schema.
- **How we checked:** the AI added a trainer-overlap `EXCLUDE` constraint (`btree_gist`), a partial unique index for the active card, and two triggers. `schema.sql` ran on an empty PostgreSQL 17 with exit code 0; 12 bad writes were rejected, including 50 classes on a 10-class plan, returning a class to a full pack, and lowering a plan below what a member has left. Accepted as they should be: back-to-back classes, 9 and 10 classes left, and raising a plan's class count. **Limit:** one session at a time, so the booking race (D4) is not covered, and `booked_count` drift is left to the booking SQL.
- **Fix:** hand-written section at the end of `schema.sql`; D1 rules 4 and 7 added.
- **Checked by Suttitat Sansuwan:** Suttitat Sansuwan kept asking whether the list was complete, chose to add the `classes_left` limit, and approved adding and testing the rules.

## 17. Summary table, then DuckDB (14 Dec)

- **Prompts:** "sanity check D2 again.", "Yes, add it", "Can't we use timestamptz?", "do we really need check_in_summary?", "Can't we use OLAP for it? instead of a new table?", "Use DuckDB instead".
- **What the AI answered:** the sanity check found no diagram screenshot, no weekly summary table although D1 promised one, and a stale note in the DBML. The AI added `check_in_summary`, changed it to `hour_start timestamptz` when asked, then removed it when the team chose DuckDB on nightly Parquet files.
- **What was wrong:** the AI presented the table as needed. Its main reason, keeping totals after old check-ins are deleted, depended on its own 2-year assumption. It also said Postgres could add up a week within 10 seconds, but it said it had not measured that. The first design used `visit_date` and `hour_of_day`; Suttitat Sansuwan's `timestamptz` suggestion fitted better. Later timings in Kam's entry 2 (`perf/D3_RESULTS.md`) show Q5 on about 11 million rows taking 0.4 s to 3.0 s, so the table was not needed for speed.
- **How we checked:** the table version was run on the temporary PostgreSQL 17: a nightly rollup run twice gave the same totals, a 23:30 UTC swipe showed as 03:00 Dubai time, and a half hour, a duplicate hour and an unknown location were rejected. After the table was removed: `schema.sql` exit code 0, 10 tables, 12 bad writes rejected, and a search of the DBML, `schema.sql` and D1 found no leftover mention of the table.
- **Fix:** D1 sections 5.3 and 7 now describe nightly Parquet files read by DuckDB, with no names or card numbers in them. **Not built in that session:** the Parquet export and the DuckDB queries. The decision is for the ADR (`draft/D5_ADR.md`).
- **Checked by Suttitat Sansuwan:** Suttitat Sansuwan questioned whether the table was needed and whether OLAP could replace it, suggested `timestamptz`, and made the final choice of DuckDB.

## 18. Review of the merged PR 3 (16 Dec)

- **Prompt:** "Which step are we on now? Can you check the PR, that we just merged to main?"
- **What the AI answered:** PR 3 (Kam's branch) added `seed.sql`, `queries.sql` and `draft/D5_ADR.md`. The AI read the files and the brief, ran `schema.sql`, `seed.sql` and `queries.sql` on a temporary PostgreSQL 17 in its scratch folder (not the team database), and reported: everything runs, about 24,700 bookings, every check shows 0. Problems found: (1) the seed marks swipes `allowed` by dates only, so 1,457 of about 11,800 swipes are allowed for packs that are used up, against D1 rule 3 (`seed.sql` lines 302 and 326); (2) D1 says Parquet files, the ADR says a DuckDB file copied from PostgreSQL; (3) no query results saved and no `EXPLAIN ANALYZE`; (4) the Q8 check adds up the same rows two ways, so it can hardly fail. It also gave a status table: D1 and D2 done, D3 unfinished, D4, D6 and D7 missing, D5 a draft.
- **What was wrong:** the 1,457 came from one query the AI wrote itself and was not computed a second way in that answer. "Which step are we on" was the AI's reading of the repo and the brief's timeline, not the team's own plan.
- **How we checked:** the files were read in full and run. The 1,457 was checked later in entry 21: after the door rule was added, the seed gave 1,803 denied swipes of 11,829 (the seed comment says about 4% denied, about 470). 470 plus 1,457 is close to 1,803 but not equal, because the random draw changed with the clock and the new rule also accepts a swipe if the last class was booked after it; this is **not reconciled exactly**.
- **Checked by Suttitat Sansuwan:** Suttitat Sansuwan read the AI's findings and the status table, and used them to choose the next work (entries 19 to 21).

## 19. Problems in D3, D4 and D5, with sources (16 Dec)

- **Prompt:** "What is the problem in D3, D4 and D5? Sources the location to me."
- **What the AI answered:** a list with file and line for each problem. D3: the seed rule (`seed.sql:302`, `:326`), no saved results (`queries.sql:1`), no `EXPLAIN ANALYZE` (a search of the SQL found none), the Q6 check skips used-up packs (`queries.sql:331`), the weak Q8 check (`queries.sql:374`). D4: missing; the schema only has a counter limit (`schema.sql:70`), `classes_left >= 0` (`:44`) and a unique booking per member and class (`:109`). D5: still a draft with TODOs (`D5_ADR.md:3`), no measurement of Q5 (`:25`, `:63`, `:67`), copy not timed (`:44`), the Parquet mismatch (`D5_ADR.md:40` against `D1_requirements.md:90`, `:108`), and "every business rule is enforced in PostgreSQL" (`D5_ADR.md:38`) while the schema does not check that a membership is valid on the class date.
- **What was wrong:** no wrong item was found. Line numbers come from the files as they were on 16 Dec and will move after edits. One caution: the AI said the indexes already exist in `schema.sql`, so a "before" plan needs them dropped; this was reasoning, not run.
- **How we checked:** the AI re-read the files to get the line numbers and searched the repo for `EXPLAIN` and booking-related SQL. The D4 and D5 problems are **still open** after entries 20 and 21, except the Parquet mismatch and the "every rule" sentence.
- **Checked by Suttitat Sansuwan:** Suttitat Sansuwan read the list and decided: fix the Parquet mismatch, enforce every business rule, and "for others problems, it's ok, just leave it for now".

## 20. D1 aligned with the ADR (16 Dec)

- **Prompt:** "Fix D1 to align with this. It is not practical to write 2 update/insert query to 2 databases, so we copied instead."
- **What the AI answered:** `draft/D1_requirements.md` now says the DuckDB analytics copy is a nightly copy from PostgreSQL, and that the application writes to PostgreSQL only (sections 5.3 and 7, three places). The reason is Suttitat Sansuwan's: writing every change to two databases is not practical, so the second one is a copy.
- **What was wrong:** no mistake was found. `D1_requirements.pdf` still has the old Parquet wording until it is exported again. Entry 17 above still says "Parquet" because it records what was decided on 14 Dec.
- **How we checked:** after the edit, a search of the `.md` files for "Parquet" found no hit in `D1_requirements.md` (only in entry 17 of this log). The PDF was not rebuilt and the page count was not checked again.
- **Checked by Suttitat Sansuwan:** Suttitat Sansuwan gave the reason and the direction (D1 follows the ADR), and read the result.

## 21. Business rules enforced in `schema.sql` (16 Dec)

- **Prompt:** "Let's enforce every business rules."
- **What the AI answered:** triggers at the end of `schema.sql` for D1 section 3: a class is booked only before it starts and with a membership valid on the class day; a monthly or yearly membership is used before a pack; `booked_count` and `classes_left` are recounted by the database (so a full class and an empty pack reject the booking); cancelling only before the start; no deleting bookings; moving a class or a membership cannot break a booking; a class pack lasts its plan's duration; the door stores `denied` instead of a wrong `allowed`; and `mark_no_shows()` for unmarked bookings after a class ends. `seed.sql` and `trainer/test_trainer.sql` set `pulsefit.loading_history = 'on'`, because they load past data. This also corrected the seed problem from entry 18.
- **What was wrong (two AI slips, found by running):** (1) the AI's first rule tests used class ids 900 to 902, which already exist in the seed, so the run failed for the wrong reason; the ids were changed to 900900 and up. (2) The AI's Python script to edit `test_trainer.sql` did not run (Python is not installed here), so the first trainer test failed with "a class can be booked only before it starts"; the AI redid the edit with `sed`. Design change before the first run: the counters are recounted, not added to, because the trainer test inserts a class with `booked_count` already 1.
- **How we checked:** on a new temporary PostgreSQL 17 (scratch folder, not the team database): `schema.sql` ran; the 9 seed checks and the 9 query checks show 0; `trainer.sql` and `test_trainer.sql` ran ("All trainer checks passed"). Bad writes rejected: a full class, an empty pack, an expired membership, a booked time after the class start, marking attendance before the class, deleting a booking, moving a class outside a membership, a pack booking while a monthly one is valid. A swipe from a used-up pack and from an expired membership was stored as `denied`; a cancellation returned the class to the pack. Two sessions went for the last place in a class (one held its transaction open for 2 seconds): one booking was stored, the other was rejected by `session_not_overbooked`, and the class ended with `booked_count` 1 and 1 booking row.
- **Limits:** the rule tests were a throwaway script in the scratch folder, not saved in the repo, and the two-session test ran once. Not tested: rebooking after a cancel, `mark_no_shows()`, changing a membership's dates, the pack duration rule. `mark_no_shows()` needs someone to run it on a schedule. The `loading_history` switch protects against mistakes, not against someone who sets it on purpose. This is not yet the D4 test. The changes are not committed.
- **Checked by Suttitat Sansuwan:** Suttitat Sansuwan decided to enforce every rule in the database, read the AI's summary and its limits, and chose to leave the other D3 to D5 problems for later.

## 22. Renaming all files to `DX_name` (17 Dec)

- **Prompt:** "Can you rename all the files to follow these structure? `DX_name.xxx`. If it's something that we need to run in order (for example `.sql` files) then it is ok to name it as `DX_n_name.xxx` where n is the order that we run it."
- **What the AI answered:** it listed the tracked files and read their text for references, then renamed 27 files with `git mv`, so history follows them. Run order files: `D2_1_schema.sql`, `D2_2_auth_stub.sql`, `D2_3_rls.sql`, `D2_4_rls_test.sql`, `D2_5` and `D2_6` (the two migrations, as `_up` and `_down`), `D3_1_seed.sql`, `D3_2_seed_rls_demo.sql`, `D3_3_queries.sql`, `D3_4` to `D3_6` (the three `perf` scripts). Other files: `D3_run_perf.sh`, `D3_RESULTS.md`, the three `D3_results_*.txt`, `D4_race.py`, `D4_run.py`, `D4_cancel_rebook.py`, the two `D4_results_*.jsonl`, `D2_rls_test_results_16dec.txt` and `D5_ADR_2.md`. Files that already matched were left alone. It then replaced the old names in the comments, the ADRs, the DBML and the perf notes with a Perl script.
- **What was wrong (found by the AI when it read its own diff, not by a run):**
  1. The script changed the file names inside `D3_run_perf.sh`, but not the output name `perf/results_$stage.txt`, so a rerun would have written to the old name. Fixed with `sed`.
  2. `D4_run.py` has `from race import *`; after the rename that import would fail. Changed to `from D4_race import *`. `D4_cancel_rebook.py` opens `D4_run.py` by name, and the script had already updated that line.
  3. The prefix `D0` for `FINAL_PROJECT_brief.pdf` was the AI's own choice (the brief is not a deliverable); the user was told so.
  4. The migrations were numbered `D2_5` and `D2_6`, as if they run after the RLS test. They are upgrade paths for an older schema, not further steps; this was said in the answer, and the numbering is open.
- **Not done:** `trainer/` is untracked and in `.gitignore`, so it was not renamed and its files still mention `schema.sql`. The two PDFs (`D1_requirements.pdf` and the brief) may still show old names; the AI cannot edit them. Nothing was committed by the AI in this step.
- **How we checked:** `git status` showed the 27 renames; the changed lines of the diff were read; a search for `from race`, `results_`, `.jsonl`, `schema.sql`, `rls.sql` and `seed` in the Python files found the import slip. **No script or SQL file was run after the rename**, so a broken path in a test or perf script is still possible.
- **Checked by Suttitat Sansuwan:** Suttitat Sansuwan read the AI's result (the list of renamed files and the open points) and checked it before using it.
