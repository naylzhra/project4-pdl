-- Deterministic fixture; no data loss even when run after loading real data.
BEGIN;
DELETE FROM popularity_history;
INSERT INTO movies (movie_id, title, release_year)
VALUES ('tt99999991', 'Fixture A', 2020), ('tt99999992', 'Fixture B', 2020)
ON CONFLICT (movie_id) DO NOTHING;

INSERT INTO popularity_history (movie_id, rank, valid_from, valid_to) VALUES
('tt99999991', 1, '2025-01-06', '2025-01-13'),
('tt99999991', 3, '2025-01-13', '2025-01-20'),
('tt99999991', 2, '2025-01-27', '2025-02-03'),
('tt99999992', 2, '2025-01-06', '2025-01-20');

DO $$
BEGIN
    -- Selection clips both ends and removes ranks outside the predicate.
    IF (SELECT count(*) FROM popularity_selection('2025-01-09','2025-01-16',2)) <> 2
       OR NOT EXISTS (
           SELECT 1 FROM popularity_selection('2025-01-09','2025-01-16',2)
           WHERE movie_id='tt99999991' AND rank=1
             AND valid_from='2025-01-09' AND valid_to='2025-01-13'
       )
       OR NOT EXISTS (
           SELECT 1 FROM popularity_selection('2025-01-09','2025-01-16',2)
           WHERE movie_id='tt99999992' AND rank=2
             AND valid_from='2025-01-09' AND valid_to='2025-01-16'
       ) THEN RAISE EXCEPTION 'FAIL: selection'; END IF;
    RAISE NOTICE 'PASS: selection';

    -- Projection merges the first two periods after rank is removed, but
    -- must retain the gap Jan 20–27.
    IF (SELECT count(*) FROM popularity_projection('2025-01-06','2025-02-03')
        WHERE movie_id='tt99999991') <> 2
       OR NOT EXISTS (
           SELECT 1 FROM popularity_projection('2025-01-06','2025-02-03')
           WHERE movie_id='tt99999991' AND valid_from='2025-01-06' AND valid_to='2025-01-20'
       )
       OR NOT EXISTS (
           SELECT 1 FROM popularity_projection('2025-01-06','2025-02-03')
           WHERE movie_id='tt99999991' AND valid_from='2025-01-27' AND valid_to='2025-02-03'
       ) THEN RAISE EXCEPTION 'FAIL: projection'; END IF;
    RAISE NOTICE 'PASS: projection';

    -- Half-open endpoint semantics (13 Jan is the new rank, not old).
    IF (SELECT rank FROM popularity_timeslice('2025-01-13')
        WHERE movie_id='tt99999991') IS DISTINCT FROM 3
       OR EXISTS (SELECT 1 FROM popularity_timeslice('2025-01-20'))
       OR EXISTS (SELECT 1 FROM popularity_timeslice('2025-02-03'))
       OR (SELECT count(*) FROM popularity_timeslice('2025-01-06')) <> 2
       THEN RAISE EXCEPTION 'FAIL: timeslice'; END IF;
    RAISE NOTICE 'PASS: timeslice';

    -- 4 days in #1, 7 in #3, 3 in #2 (14 total, weighted rank 2.21).
    IF NOT EXISTS (
        SELECT 1 FROM popularity_top_period('2025-01-09','2025-01-30')
        WHERE movie_id='tt99999991' AND best_rank=1 AND days_at_number_one=4
          AND days_in_top10=14 AND average_rank=2.21
    ) THEN RAISE EXCEPTION 'FAIL: top period'; END IF;
    RAISE NOTICE 'PASS: top period';

    BEGIN
        INSERT INTO popularity_history (movie_id,rank,valid_from,valid_to)
        VALUES ('tt99999991', 4, '2025-01-10','2025-01-14');
        RAISE EXCEPTION 'FAIL: overlapping movie accepted';
    EXCEPTION WHEN exclusion_violation THEN
        RAISE NOTICE 'PASS: movie overlap constraint';
    END;
    BEGIN
        INSERT INTO popularity_history (movie_id,rank,valid_from,valid_to)
        VALUES ('tt99999992', 2, '2025-01-27','2025-02-03');
        RAISE EXCEPTION 'FAIL: conflicting rank accepted';
    EXCEPTION WHEN exclusion_violation THEN
        RAISE NOTICE 'PASS: rank overlap constraint';
    END;
    BEGIN
        INSERT INTO popularity_history (movie_id,rank,valid_from,valid_to)
        VALUES ('tt99999991', 11, '2025-02-03','2025-02-10');
        RAISE EXCEPTION 'FAIL: invalid rank accepted';
    EXCEPTION WHEN check_violation THEN
        RAISE NOTICE 'PASS: rank check';
    END;
    BEGIN
        INSERT INTO popularity_history (movie_id,rank,valid_from,valid_to)
        VALUES ('tt99999991', 1, '2025-02-03','infinity');
        RAISE EXCEPTION 'FAIL: infinite rank accepted';
    EXCEPTION WHEN check_violation THEN
        RAISE NOTICE 'PASS: finite validity check';
    END;
END;
$$;
ROLLBACK;
