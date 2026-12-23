-- Run after setup/schema (paths are inside the project's Docker container).
BEGIN;
CREATE TEMP TABLE stg_pop_movies (
    movie_id TEXT, title TEXT, release_year SMALLINT, netflix_id BIGINT
) ON COMMIT DROP;
CREATE TEMP TABLE stg_popularity (
    movie_id TEXT, rank SMALLINT, valid_from DATE, valid_to DATE
) ON COMMIT DROP;

\copy stg_pop_movies FROM '/workspace/data/processed/popularity/movies.csv' WITH (FORMAT csv, HEADER true)
\copy stg_popularity FROM '/workspace/data/processed/popularity/popularity_history.csv' WITH (FORMAT csv, HEADER true)

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM stg_popularity)
       OR NOT EXISTS (SELECT 1 FROM stg_pop_movies) THEN
        RAISE EXCEPTION 'Empty popularity dataset; keeping current data';
    END IF;
    IF EXISTS (
        SELECT 1 FROM stg_popularity p
        WHERE NOT EXISTS (SELECT 1 FROM stg_pop_movies m WHERE m.movie_id = p.movie_id)
    ) THEN
        RAISE EXCEPTION 'Popularity dataset contains unmapped movie IDs';
    END IF;
END;
$$;

-- Preserve identities and metadata already supplied by availability/rating.
INSERT INTO movies (movie_id, title, release_year, netflix_id)
SELECT movie_id, title, release_year, netflix_id FROM stg_pop_movies
ON CONFLICT (movie_id) DO NOTHING;

-- Replacement is limited to popularity_history; availability/rating are untouched.
DELETE FROM popularity_history;
INSERT INTO popularity_history (movie_id, rank, valid_from, valid_to)
SELECT movie_id, rank, valid_from, valid_to FROM stg_popularity;
COMMIT;

SELECT count(DISTINCT movie_id) AS films,
       count(*) AS periods,
       min(valid_from) AS first_day,
       max(valid_to) - 1 AS last_day
FROM popularity_history;
