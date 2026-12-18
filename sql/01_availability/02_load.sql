BEGIN;

CREATE TEMP TABLE stg_movies (
    movie_id TEXT, title TEXT, release_year SMALLINT, netflix_id BIGINT
) ON COMMIT DROP;

CREATE TEMP TABLE stg_availability (
    movie_id TEXT, valid_from DATE, valid_to DATE
) ON COMMIT DROP;

\copy stg_movies       FROM '/workspace/data/processed/availability/movies.csv'               WITH (FORMAT csv, HEADER true)
\copy stg_availability FROM '/workspace/data/processed/availability/availability_history.csv' WITH (FORMAT csv, HEADER true)

INSERT INTO movies (movie_id, title, release_year, netflix_id)
SELECT movie_id, title, release_year, netflix_id FROM stg_movies
ON CONFLICT (movie_id) DO UPDATE
   SET netflix_id = COALESCE(movies.netflix_id, EXCLUDED.netflix_id);

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM stg_availability) THEN
        RAISE EXCEPTION 'availability_history.csv is empty; keeping the current data';
    END IF;
END $$;

DELETE FROM availability_history;

INSERT INTO availability_history (movie_id, valid_from, valid_to)
SELECT movie_id, valid_from, valid_to FROM stg_availability;

COMMIT;

SELECT count(DISTINCT movie_id)                            AS films,
       count(*)                                            AS periods,
       count(*) FILTER (WHERE valid_to = 'infinity')       AS still_available,
       min(valid_from)                                     AS earliest_added,
       max(valid_to) FILTER (WHERE valid_to <> 'infinity') AS latest_removed
  FROM availability_history;
