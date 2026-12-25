\set QUIET on
BEGIN;

DELETE FROM availability_history;
DELETE FROM rating_history;
DELETE FROM popularity_history;

INSERT INTO movies (movie_id, title, release_year)
VALUES ('tt99999993', 'Integration Fixture', 2020)
ON CONFLICT (movie_id) DO UPDATE
SET title = EXCLUDED.title, release_year = EXCLUDED.release_year;

INSERT INTO availability_history (movie_id, valid_from, valid_to)
VALUES ('tt99999993', '2025-01-01', '2025-02-01');

INSERT INTO rating_history (movie_id, rating, valid_from, valid_to)
VALUES ('tt99999993', 8.0, '2025-01-10', '2025-01-20'),
       ('tt99999993', 9.0, '2025-01-20', '2025-02-01');

INSERT INTO popularity_history (movie_id, rank, valid_from, valid_to)
VALUES ('tt99999993', 3, '2025-01-12', '2025-01-25');

DO $$
DECLARE
    v_actual TEXT;
BEGIN
    SELECT string_agg(
               concat_ws(' ', movie_id, daterange(valid_from, valid_to), rating, rank),
               '; ' ORDER BY valid_from
           )
    INTO v_actual
    FROM integration_temporal_join(
        '2025-01-01', '2025-02-01', 8, 3
    );

    IF v_actual IS DISTINCT FROM
       'tt99999993 [2025-01-12,2025-01-20) 8.0 3; ' ||
       'tt99999993 [2025-01-20,2025-01-25) 9.0 3'
    THEN
        RAISE EXCEPTION 'FAIL: temporal JOIN - expected %, got %',
                        'two intersections', v_actual;
    END IF;
    RAISE NOTICE 'PASS: temporal JOIN';

    IF (SELECT count(*) FROM integration_temporal_union(
            '2025-01-01', '2025-02-01'
        ) WHERE movie_id = 'tt99999993') <> 5
       OR NOT EXISTS (
           SELECT 1
             FROM integration_temporal_union('2025-01-01', '2025-02-01')
            WHERE movie_id = 'tt99999993'
              AND valid_from = '2025-01-12'
              AND valid_to = '2025-01-20'
              AND sources = ARRAY['availability', 'popularity', 'rating']
       )
       OR NOT EXISTS (
           SELECT 1
             FROM integration_temporal_union('2025-01-01', '2025-02-01')
            WHERE movie_id = 'tt99999993'
              AND valid_from = '2025-01-01'
              AND valid_to = '2025-01-10'
              AND sources = ARRAY['availability']
       ) THEN
        RAISE EXCEPTION 'FAIL: temporal UNION';
    END IF;
    RAISE NOTICE 'PASS: temporal UNION';

    SELECT string_agg(daterange(valid_from, valid_to)::TEXT, ' ' ORDER BY valid_from)
        INTO v_actual
        FROM integration_set_difference(
          '2025-01-01', '2025-02-01', 8, 3
      )
     WHERE movie_id = 'tt99999993';

    IF v_actual IS DISTINCT FROM
       '[2025-01-01,2025-01-12) [2025-01-25,2025-02-01)'
    THEN
        RAISE EXCEPTION 'FAIL: set difference - expected %, got %',
                        'availability minus qualification', v_actual;
    END IF;
    RAISE NOTICE 'PASS: temporal SET DIFFERENCE';

    BEGIN
        PERFORM integration_temporal_join(
            '2025-01-01', '2025-02-01', 0, 3
        );
        RAISE EXCEPTION 'FAIL: invalid rating accepted';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM NOT LIKE '%Minimum rating%' THEN
            RAISE EXCEPTION 'FAIL: unexpected validation error %', SQLERRM;
        END IF;
        RAISE NOTICE 'PASS: parameter validation';
    END;
END;
$$;

ROLLBACK;
\echo 'All integration tests passed.';
