#!/bin/sh
# Two real sessions book the last place of a class at the same moment. Needs the pgbench setup (D4_pgbench_setup.sql) done.
# Usage: PGPORT=55432 PGUSER=postgres PGHOST=localhost sh tests/booking_race/D4_two_sessions.sh pf
DB=${1:-pf}
psql -q -d $DB -c "select race_reset(); truncate race_log; delete from pulsefit.booking where class_session_id=(select id from race_session)" >/dev/null
psql -q -d $DB -c "insert into pulsefit.booking (class_session_id, member_id, membership_id) select (select id from race_session), member_id, membership_id from race_map where k < 29; update pulsefit.class_session set booked_count = 29 where class_session_id=(select id from race_session)" >/dev/null
echo "The class has 29 of 30 places taken. Session A (member 100) and session B (member 99) both book the last place."
cat > sess_a.sql <<SQL
begin;
select set_config('request.jwt.claims', json_build_object('sub', auth_user_id)::text, true) from pulsefit.member where member_id = 100 \gset
select (select id from race_session) as sess, membership_id as ms from race_map where member_id = 100 \gset
set local role authenticated;
select 'A starts ' || to_char(clock_timestamp(), 'SS.MS') as t \gset
\echo :t
select pulsefit.book_class(:sess, :ms) as a_booking_id;
select pg_sleep(3);
select 'A commits ' || to_char(clock_timestamp(), 'SS.MS');
commit;
SQL
cat > sess_b.sql <<SQL
begin;
select set_config('request.jwt.claims', json_build_object('sub', auth_user_id)::text, true) from pulsefit.member where member_id = 99 \gset
select (select id from race_session) as sess, membership_id as ms from race_map where member_id = 99 \gset
set local role authenticated;
\timing on
select 'B starts ' || to_char(clock_timestamp(), 'SS.MS') as t \gset
\echo :t
select pulsefit.book_class(:sess, :ms) as b_booking_id;
select 'B answered ' || to_char(clock_timestamp(), 'SS.MS');
commit;
SQL
psql -q -tA -d $DB -f sess_a.sql 2>&1 | sed 's/^/[A] /' &
sleep 1
psql -q -tA -d $DB -f sess_b.sql 2>&1 | sed 's/^/[B] /' &
wait
rm -f sess_a.sql sess_b.sql
psql -d $DB -f tests/booking_race/D4_pgbench_result.sql | sed -n 1,3p
