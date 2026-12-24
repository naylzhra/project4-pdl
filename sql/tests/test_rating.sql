\set QUIET on
BEGIN;
INSERT INTO movies (movie_id, title, release_year)
VALUES ('tt99999981', 'Rating Fixture A', 2020), ('tt99999982', 'Rating Fixture B', 2020);

CREATE FUNCTION pg_temp.expect(p_movie TEXT, p_expected TEXT, p_name TEXT) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v TEXT;
BEGIN
    SELECT coalesce(string_agg(rating || ' ' || valid_period, ' ' ORDER BY valid_from), '(none)')
      INTO v FROM rating_history WHERE movie_id = p_movie;
    IF v <> p_expected THEN RAISE EXCEPTION 'FAIL: % - expected %, got %', p_name, p_expected, v; END IF;
    RAISE NOTICE 'PASS: %', p_name;
END $$;

CREATE FUNCTION pg_temp.expect_error(p_sql TEXT, p_like TEXT, p_name TEXT) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        EXECUTE p_sql;
        SET CONSTRAINTS ALL IMMEDIATE;
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM NOT LIKE p_like THEN RAISE EXCEPTION 'FAIL: % - unexpected error %', p_name, SQLERRM; END IF;
        RAISE NOTICE 'PASS: %', p_name;
        RETURN;
    END;
    RAISE EXCEPTION 'FAIL: % - no error raised', p_name;
END $$;

\o /dev/null
SELECT rating_record('tt99999981', 7.0, '2024-01-01');
SELECT pg_temp.expect('tt99999981', '7.0 [2024-01-01,infinity)', 'first observation opens a period');

SELECT rating_record('tt99999981', 7.0, '2024-02-01');
SELECT pg_temp.expect('tt99999981', '7.0 [2024-01-01,infinity)', 'unchanged rating adds no tuple');

SELECT rating_record('tt99999981', 7.2, '2024-03-01');
SELECT pg_temp.expect('tt99999981', '7.0 [2024-01-01,2024-03-01) 7.2 [2024-03-01,infinity)',
                      'changed rating closes the previous period');

SELECT pg_temp.expect_error($$SELECT rating_record('tt99999981', 6.0, '2024-02-01')$$, '%precedes recorded history%',
                            'out-of-order observation is rejected');

SELECT vt_update('rating_history', '{"movie_id":"tt99999981"}', '2024-02-01', '2024-03-01', '{"rating":7.1}');
SELECT pg_temp.expect('tt99999981',
                      '7.0 [2024-01-01,2024-02-01) 7.1 [2024-02-01,2024-03-01) 7.2 [2024-03-01,infinity)',
                      'past correction splits a period');

SELECT vt_delete('rating_history', '{"movie_id":"tt99999981"}', '2024-05-01');
SELECT pg_temp.expect_error($$SELECT rating_record('tt99999981', 6.0, '2024-04-01')$$, '%precedes recorded history%',
                            'observation inside a closed period is rejected');
SELECT rating_record('tt99999981', 7.2, '2024-06-01');
SELECT pg_temp.expect('tt99999981',
                      '7.0 [2024-01-01,2024-02-01) 7.1 [2024-02-01,2024-03-01) 7.2 [2024-03-01,2024-05-01) 7.2 [2024-06-01,infinity)',
                      'a gap without rating is preserved');

SELECT pg_temp.expect_error($$INSERT INTO rating_history VALUES ('tt99999982', 11, '2024-01-01')$$,
                            '%rating_valid_value%', 'rating outside 1-10 is rejected');
SELECT pg_temp.expect_error($$SELECT rating_record('tt99999982', 7.25, '2024-01-01')$$,
                            '%at most one decimal%', 'rating is not silently rounded');
SELECT pg_temp.expect_error($$INSERT INTO rating_history VALUES ('tt99999982', 5, '2024-01-01', '2024-01-01')$$,
                            '%rating_valid_interval%', 'empty interval is rejected');
SELECT pg_temp.expect_error($$INSERT INTO rating_history VALUES ('tt99999982', 5, '2024-01-01', '2024-03-01'),
                                                                ('tt99999982', 6, '2024-02-01', '2024-04-01')$$,
                            '%rating_pk%', 'two ratings on one date are rejected');
SELECT pg_temp.expect_error($$INSERT INTO rating_history VALUES ('tt99999982', 5, '2024-01-01', '2024-02-01'),
                                                                ('tt99999982', 5, '2024-02-01', '2024-03-01')$$,
                            '%rating_coalesced%', 'uncoalesced adjacent periods are rejected');

-- COALESCE on deliberately uncoalesced input.
CREATE TEMP TABLE src (movie_id TEXT, rating NUMERIC(3,1), valid_from DATE, valid_to DATE);
CREATE FUNCTION pg_temp.expect_coalesce(p_expected TEXT, p_name TEXT) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v TEXT;
BEGIN
    SELECT string_agg(concat_ws(' ', movie_id, rating, daterange(valid_from, valid_to)), '; '
                      ORDER BY movie_id, valid_from, rating) INTO v FROM rating_coalesce('src');
    IF v IS DISTINCT FROM p_expected THEN
        RAISE EXCEPTION 'FAIL: % - expected %, got %', p_name, p_expected, v;
    END IF;
    RAISE NOTICE 'PASS: %', p_name;
    TRUNCATE src;
END $$;

INSERT INTO src VALUES ('a', 7.0, '2024-01-01', '2024-02-01'), ('a', 7.0, '2024-02-01', '2024-03-01'),
                       ('a', 7.2, '2024-03-01', '2024-04-01');
SELECT pg_temp.expect_coalesce('a 7.0 [2024-01-01,2024-03-01); a 7.2 [2024-03-01,2024-04-01)',
                               'coalesce merges adjacent equal ratings only');

INSERT INTO src VALUES ('a', 7.0, '2024-01-01', '2024-06-01'), ('a', 7.0, '2024-02-01', '2024-03-01'),
                       ('a', 7.0, '2024-05-01', '2024-08-01'), ('a', 7.0, '2024-01-01', '2024-06-01');
SELECT pg_temp.expect_coalesce('a 7.0 [2024-01-01,2024-08-01)', 'coalesce merges overlapping, nested and duplicate periods');

INSERT INTO src VALUES ('a', 7.0, '2024-01-01', '2024-02-01'), ('a', 7.0, '2024-02-02', 'infinity');
SELECT pg_temp.expect_coalesce('a 7.0 [2024-01-01,2024-02-01); a 7.0 [2024-02-02,infinity)',
                               'coalesce keeps a one-day gap');

INSERT INTO src VALUES ('a', 7.0, '2024-01-01', '2024-02-01'), ('a', 7.1, '2024-02-01', '2024-03-01'),
                       ('a', 7.0, '2024-03-01', '2024-04-01'), ('b', 7.0, '2024-02-01', '2024-03-01');
SELECT pg_temp.expect_coalesce('a 7.0 [2024-01-01,2024-02-01); a 7.1 [2024-02-01,2024-03-01); '
                               'a 7.0 [2024-03-01,2024-04-01); b 7.0 [2024-02-01,2024-03-01)',
                               'coalesce keeps returning values and other films apart');

DELETE FROM rating_history WHERE movie_id = 'tt99999982';
INSERT INTO rating_history VALUES ('tt99999982', 6.9, '2024-01-01', '2024-02-01'),
                                  ('tt99999982', 7.0, '2024-02-01', '2024-03-01'),
                                  ('tt99999982', 7.2, '2024-03-01', '2024-05-01'),
                                  ('tt99999982', 7.1, '2024-06-01', 'infinity');
DO $$
BEGIN
    IF (SELECT string_agg(daterange(valid_from, valid_to)::text, ' ' ORDER BY valid_from)
          FROM rating_at_least(7, '2024-02-15', '2024-09-01') WHERE movie_id = 'tt99999982')
       IS DISTINCT FROM '[2024-02-15,2024-05-01) [2024-06-01,2024-09-01)'
    THEN RAISE EXCEPTION 'FAIL: rating_at_least'; END IF;
    RAISE NOTICE 'PASS: threshold projection is clipped and coalesced';
END $$;
\o
ROLLBACK;
\echo 'All rating tests passed.'
