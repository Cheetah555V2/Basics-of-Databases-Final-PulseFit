#!/bin/sh
# Usage: PGPORT=55432 PGUSER=postgres sh perf/run_perf.sh pf   (database that already holds schema, seed and 00_scale_check_in.sql)
# Writes perf/results_<stage>.txt for the three index stages.
DB=${1:-pf}
for stage in none schema proposed; do
  psql -d "$DB" -h localhost -v stage=$stage -f perf/02_stage_indexes.sql > perf/results_$stage.txt 2>&1
  psql -d "$DB" -h localhost -f perf/01_explain.sql >> perf/results_$stage.txt 2>&1
done
