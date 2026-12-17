# Decision list (S12 Step 2)

Every place where we chose something. ADR-1 is the twist (`D5_ADR.md`); ADR-2 is the critical write (`D5_ADR_2.md`). The rest are short decisions with their reason.

| # | Decision | What we chose | Why (number) | Where |
|---|---|---|---|---|
| 1 | Where the twist lives | PostgreSQL stays the source of truth; check-ins are copied every night into DuckDB for weekly analytics | 210,000 check-ins a week must not slow the door (peak 10 writes per second, under 300 ms). Not yet measured: see "To measure" | ADR-1 |
| 2 | How the critical write is made safe | One conditional UPDATE per booking in one transaction (class, then pack, then booking), with CHECK constraints and a unique index as the last defence | 100 members at once on a 30-place class gave exactly 30 bookings in 5 of 5 runs; without a lock it gave 100 | ADR-2 |
| 3 | Managed or self-hosted | Managed PostgreSQL (Supabase for the project) | A team of students has nobody to run backups or upgrades; a 5-minute RPO needs point-in-time recovery, which the managed service sells. The Free plan used for the project has no backups, so the project is not at the RPO of the real design | Not a separate ADR; RPO in ADR-1 |
| 4 | What we cache | Nothing | All reads together average about 1 per second (peak 50), and PostgreSQL answers the free-places list well inside the 5 seconds D1 allows; a cache would add a second copy that can be wrong | Not a separate ADR |
| 5 | What we keep and delete | Raw check-ins 2 years in PostgreSQL; the DuckDB copy (no names or contact details) longer. If the table grows too large, old check-ins can be deleted from PostgreSQL earlier (only days whose row counts match in DuckDB, which then needs a backup), with no effect on head office analytics. Monthly partitions: not decided | About 4.4 GB of check-ins a year with indexes, so the table stays small enough for now; revisit partitions if size passes the 5.4 GB estimate by a clear margin (trigger in ADR-1) | ADR-1 |
| 6 | Who may see and change what | Row level security in PostgreSQL (policies by login), a view for the trainer roster, booking through functions, own roles for the door reader and the nightly job | D1 section 5.4: contact details only for front desk and managers; a member must not change a class counter or a pack. The booking function is ADR-2 | `D2_3_rls.sql`, `tests/rls/D2_4_rls_test.sql` |
