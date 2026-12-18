\set QUIET on
\pset footer off
BEGIN;

CREATE FUNCTION pg_temp.state(p_table regclass, p_movie TEXT) RETURNS text LANGUAGE plpgsql AS $$
DECLARE v text;
BEGIN
    EXECUTE format($q$
        SELECT string_agg(valid_period::text
                          || coalesce(' ' || nullif((to_jsonb(t) - 'movie_id' - 'valid_from' - 'valid_to' - 'valid_period')::text, '{}'), ''),
                          ' ' ORDER BY valid_from)
          FROM %s t WHERE movie_id = $1 $q$, p_table)
       INTO v USING p_movie;
    RETURN coalesce(v, '(none)');
END $$;

CREATE FUNCTION pg_temp.expect(p_table regclass, p_movie TEXT, p_expected TEXT, p_label TEXT) RETURNS text LANGUAGE plpgsql AS $$
DECLARE v_actual text := pg_temp.state(p_table, p_movie);
BEGIN
    IF v_actual IS DISTINCT FROM p_expected THEN
        RAISE EXCEPTION 'FAIL [%]: expected "%" got "%"', p_label, p_expected, v_actual;
    END IF;
    RETURN 'PASS  ' || p_label;
END $$;

CREATE FUNCTION pg_temp.expect_error(p_sql TEXT, p_label TEXT) RETURNS text LANGUAGE plpgsql AS $$
BEGIN
    EXECUTE p_sql;
    SET CONSTRAINTS ALL IMMEDIATE;
    RAISE EXCEPTION 'FAIL [%]: statement succeeded but should have failed', p_label;
EXCEPTION WHEN raise_exception OR foreign_key_violation OR exclusion_violation OR check_violation THEN
    IF SQLERRM LIKE 'FAIL [%' THEN RAISE; END IF;
    RETURN 'PASS  ' || p_label || '  (' || SQLERRM || ')';
END $$;

INSERT INTO movies (movie_id, title, release_year) VALUES
    ('tt9900001', 'Synthetic Film A', 2010),
    ('tt9900002', 'Synthetic Film B', 2015);

CREATE TEMP TABLE demo_rating_history (
    movie_id     TEXT NOT NULL,
    rating      NUMERIC(3,1) NOT NULL,
    valid_from   DATE NOT NULL,
    valid_to     DATE NOT NULL DEFAULT 'infinity',
    valid_period DATERANGE GENERATED ALWAYS AS (daterange(valid_from, valid_to, '[)')) STORED,
    PRIMARY KEY (movie_id, valid_period WITHOUT OVERLAPS)
);

\echo '=== INSERT on availability_history (no value columns) ==============='
SELECT vt_insert('availability_history', '{"movie_id":"tt9900001"}', '2020-01-01', '2020-07-01');
SELECT pg_temp.expect('availability_history', 'tt9900001', '[2020-01-01,2020-07-01)', 'insert into empty history');

SELECT vt_insert('availability_history', '{"movie_id":"tt9900001"}', '2021-01-01');
SELECT pg_temp.expect('availability_history', 'tt9900001', '[2020-01-01,2020-07-01) [2021-01-01,infinity)', 'insert disjoint open period');

SELECT vt_insert('availability_history', '{"movie_id":"tt9900001"}', '2020-07-01', '2020-09-01');
SELECT pg_temp.expect('availability_history', 'tt9900001', '[2020-01-01,2020-09-01) [2021-01-01,infinity)', 'insert adjacent period is coalesced');

SELECT vt_insert('availability_history', '{"movie_id":"tt9900001"}', '2020-08-01', '2021-02-01');
SELECT pg_temp.expect('availability_history', 'tt9900001', '[2020-01-01,infinity)', 'insert overlapping both periods merges them');

SELECT vt_insert('availability_history', '{"movie_id":"tt9900001"}', '2022-01-01', '2022-02-01');
SELECT pg_temp.expect('availability_history', 'tt9900001', '[2020-01-01,infinity)', 'insert covered period is a no-op');

SELECT pg_temp.expect_error($$SELECT vt_insert('availability_history', '{"movie_id":"tt9900001"}', '2022-01-01', '2022-01-01')$$, 'reject empty period');
SELECT pg_temp.expect_error($$SELECT vt_insert('availability_history', '{"movie_id":"tt9900001"}', '2022-05-01', '2022-01-01')$$, 'reject reversed period');
SELECT pg_temp.expect_error($$SELECT vt_insert('availability_history', '{"movie_id":"tt0000000"}', '2022-01-01')$$,               'reject unknown movie');
SELECT pg_temp.expect_error($$SELECT vt_insert('availability_history', '{"film":"tt9900001"}', '2022-01-01')$$,                    'reject unknown key column');
SELECT pg_temp.expect_error($$SELECT vt_insert('availability_history', '{"movie_id":"tt9900001"}', '2022-01-01', 'infinity', '{"rating":7}')$$, 'reject unknown value column');
SELECT pg_temp.expect_error($$INSERT INTO availability_history VALUES ('tt9900001','2023-01-01','2023-02-01')$$, 'constraint rejects raw overlapping INSERT');
SELECT pg_temp.expect_error($$INSERT INTO availability_history VALUES ('tt9900001','2019-12-01','2020-01-01')$$, 'constraint rejects raw adjacent INSERT');

\echo '=== DELETE on availability_history ================================='
SELECT vt_delete('availability_history', '{"movie_id":"tt9900001"}', '2021-03-01', '2021-06-01');
SELECT pg_temp.expect('availability_history', 'tt9900001', '[2020-01-01,2021-03-01) [2021-06-01,infinity)', 'delete inside a period splits it');

SELECT vt_delete('availability_history', '{"movie_id":"tt9900001"}', '2019-01-01', '2020-02-01');
SELECT pg_temp.expect('availability_history', 'tt9900001', '[2020-02-01,2021-03-01) [2021-06-01,infinity)', 'delete overlapping the start trims it');

SELECT vt_delete('availability_history', '{"movie_id":"tt9900001"}', '2021-01-01', '2021-08-01');
SELECT pg_temp.expect('availability_history', 'tt9900001', '[2020-02-01,2021-01-01) [2021-08-01,infinity)', 'delete across a gap trims both periods');

SELECT vt_delete('availability_history', '{"movie_id":"tt9900001"}', '2023-01-01');
SELECT pg_temp.expect('availability_history', 'tt9900001', '[2020-02-01,2021-01-01) [2021-08-01,2023-01-01)', 'open-ended delete closes the open period');

SELECT vt_delete('availability_history', '{"movie_id":"tt9900001"}', '2024-01-01', '2024-02-01') AS rows_affected;
SELECT pg_temp.expect('availability_history', 'tt9900001', '[2020-02-01,2021-01-01) [2021-08-01,2023-01-01)', 'delete outside history is a no-op');

SELECT movie_id, valid_from, valid_to, valid_period FROM availability_history ORDER BY movie_id, valid_from;

SELECT vt_delete('availability_history', '{"movie_id":"tt9900001"}', '2020-01-01', '2024-01-01');
SELECT pg_temp.expect('availability_history', 'tt9900001', '(none)', 'delete covering all periods removes them');

\echo '=== INSERT / UPDATE / DELETE on a table with a value column ========'
SELECT vt_insert('demo_rating_history', '{"movie_id":"tt9900002"}', '2020-01-01', 'infinity', '{"rating":7.5}');
SELECT pg_temp.expect('demo_rating_history', 'tt9900002', '[2020-01-01,infinity) {"rating": 7.5}', 'insert with value');

SELECT pg_temp.expect_error($$SELECT vt_insert('demo_rating_history', '{"movie_id":"tt9900002"}', '2021-01-01', 'infinity', '{"rating":8.0}')$$,
                            'insert overlapping a different value is rejected');

SELECT vt_update('demo_rating_history', '{"movie_id":"tt9900002"}', '2021-01-01', '2021-07-01', '{"rating":8.1}');
SELECT pg_temp.expect('demo_rating_history', 'tt9900002',
    '[2020-01-01,2021-01-01) {"rating": 7.5} [2021-01-01,2021-07-01) {"rating": 8.1} [2021-07-01,infinity) {"rating": 7.5}',
    'update in the middle splits the period into three');

SELECT vt_update('demo_rating_history', '{"movie_id":"tt9900002"}', '2021-07-01', 'infinity', '{"rating":8.1}');
SELECT pg_temp.expect('demo_rating_history', 'tt9900002',
    '[2020-01-01,2021-01-01) {"rating": 7.5} [2021-01-01,infinity) {"rating": 8.1}',
    'update to an equal neighbouring value is coalesced');

SELECT vt_update('demo_rating_history', '{"movie_id":"tt9900002"}', '2019-01-01', '2020-06-01', '{"rating":6.9}');
SELECT pg_temp.expect('demo_rating_history', 'tt9900002',
    '[2020-01-01,2020-06-01) {"rating": 6.9} [2020-06-01,2021-01-01) {"rating": 7.5} [2021-01-01,infinity) {"rating": 8.1}',
    'update only changes periods that exist (no gap filling)');

SELECT vt_insert('demo_rating_history', '{"movie_id":"tt9900002"}', '2019-06-01', '2020-01-01', '{"rating":6.9}');
SELECT pg_temp.expect('demo_rating_history', 'tt9900002',
    '[2019-06-01,2020-06-01) {"rating": 6.9} [2020-06-01,2021-01-01) {"rating": 7.5} [2021-01-01,infinity) {"rating": 8.1}',
    'insert adjacent with equal value is coalesced');

SELECT vt_insert('demo_rating_history', '{"movie_id":"tt9900002"}', '2019-01-01', '2019-06-01', '{"rating":6.0}');
SELECT pg_temp.expect('demo_rating_history', 'tt9900002',
    '[2019-01-01,2019-06-01) {"rating": 6.0} [2019-06-01,2020-06-01) {"rating": 6.9} [2020-06-01,2021-01-01) {"rating": 7.5} [2021-01-01,infinity) {"rating": 8.1}',
    'insert adjacent with different value stays separate');

SELECT vt_delete('demo_rating_history', '{"movie_id":"tt9900002"}', '2020-03-01', '2021-03-01');
SELECT pg_temp.expect('demo_rating_history', 'tt9900002',
    '[2019-01-01,2019-06-01) {"rating": 6.0} [2019-06-01,2020-03-01) {"rating": 6.9} [2021-03-01,infinity) {"rating": 8.1}',
    'delete keeps the values of the remaining pieces');

SELECT pg_temp.expect_error($$SELECT vt_update('demo_rating_history', '{"movie_id":"tt9900002"}', '2019-01-01', '2020-01-01', '{}')$$,
                            'update without values is rejected');
SELECT pg_temp.expect_error($$SELECT vt_update('demo_rating_history', '{"movie_id":"tt9900002"}', '2019-01-01', '2020-01-01', '{"valid_to":"2030-01-01"}')$$,
                            'update of a time column is rejected');

SELECT movie_id, rating, valid_from, valid_to, valid_period FROM demo_rating_history ORDER BY valid_from;

\echo '=== all temporal DML tests passed =================================='
ROLLBACK;
