#!/bin/sh
# Check-in write time (95th percentile) with and without Q5 running, for two index stages (D1 target: under 300 ms).
# Usage: PGPORT=55432 PGUSER=postgres PGHOST=localhost sh perf/D3_9_write_under_q5.sh pf
# Needs pgbench (comes with PostgreSQL), python, and a database made by D3_4_scale_check_in.sql.
# Test copy only: it inserts rows. RATES = swipes per second, SECS = seconds per run.
DB=${1:-pf}; RATES=${RATES:-"10 50"}; SECS=${SECS:-60}
for stage in none proposed; do
  psql -q -d "$DB" -v stage=$stage -f perf/D3_6_stage_indexes.sql >/dev/null
  for rate in $RATES; do
    rm -f pgb_*
    pgbench -n -f perf/D3_7_write_insert.sql -R $rate -T $SECS -c 1 -l --log-prefix=pgb_a "$DB" >/dev/null 2>&1
    echo "index=$stage  $rate swipes/s  WITHOUT Q5: $(python perf/D3_10_percentiles.py $(ls pgb_a.* | head -1))"
    rm -f pgb_*
    pgbench -n -f perf/D3_8_q5_loop.sql -T $((SECS+10)) -c 1 "$DB" > q5_run.txt 2>&1 &
    sleep 5
    pgbench -n -f perf/D3_7_write_insert.sql -R $rate -T $SECS -c 1 -l --log-prefix=pgb_b "$DB" >/dev/null 2>&1
    echo "index=$stage  $rate swipes/s  WITH Q5 running: $(python perf/D3_10_percentiles.py $(ls pgb_b.* | head -1))"
    rm -f pgb_*
    wait
    echo "   Q5 finished $(grep 'number of transactions actually processed' q5_run.txt | sed 's/.*: //') times, $(grep 'latency average' q5_run.txt | sed 's/.*= //') average"
    rm -f q5_run.txt
  done
done
