-- perf/D3_6_stage_indexes.sql : index stages for check_in. Usage: psql -v stage=none|schema|proposed -f ...
-- none     = primary key and unique reader_event_id only (the "before")
-- schema   = the two indexes D2_1_schema.sql already has: (swiped_at) and (card_id, swiped_at)
-- proposed = schema's (card_id, swiped_at) plus a partial covering index for Q5 instead of (swiped_at)
DROP INDEX IF EXISTS pulsefit.check_in_swiped_at_idx;
DROP INDEX IF EXISTS pulsefit.check_in_card_id_swiped_at_idx;
DROP INDEX IF EXISTS pulsefit.check_in_allowed_time_loc_idx;
\if :{?stage}
\else
\set stage none
\endif
SELECT :'stage' = 'schema'   AS is_schema   \gset
SELECT :'stage' = 'proposed' AS is_proposed \gset
\if :is_schema
CREATE INDEX check_in_swiped_at_idx ON pulsefit.check_in (swiped_at);
CREATE INDEX check_in_card_id_swiped_at_idx ON pulsefit.check_in (card_id, swiped_at);
\endif
\if :is_proposed
CREATE INDEX check_in_card_id_swiped_at_idx ON pulsefit.check_in (card_id, swiped_at);
CREATE INDEX check_in_allowed_time_loc_idx ON pulsefit.check_in (swiped_at) INCLUDE (location_id) WHERE result = 'allowed';
\endif
VACUUM (ANALYZE) pulsefit.check_in;
SELECT indexname, pg_size_pretty(pg_relation_size(('pulsefit.' || indexname)::regclass)) AS size
  FROM pg_indexes WHERE schemaname = 'pulsefit' AND tablename = 'check_in' ORDER BY 1;
