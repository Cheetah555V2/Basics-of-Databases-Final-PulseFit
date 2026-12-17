#!/bin/sh
# Usage: PGPORT=55432 PGUSER=postgres sh perf/D3_run_perf.sh pf   (database that already holds schema, seed and D3_4_scale_check_in.sql)
# Writes perf/D3_results_<stage>.txt for the three index stages.
DB=${1:-pf}
for stage in none schema proposed; do
  psql -d "$DB" -h localhost -v stage=$stage -f perf/D3_6_stage_indexes.sql > perf/D3_results_$stage.txt 2>&1
  psql -d "$DB" -h localhost -f perf/D3_5_explain.sql >> perf/D3_results_$stage.txt 2>&1
done
