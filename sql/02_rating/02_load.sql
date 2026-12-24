BEGIN;

CREATE TEMP TABLE stg_rating_movies (
    movie_id TEXT, title TEXT, release_year SMALLINT, netflix_id BIGINT
) ON COMMIT DROP;

CREATE TEMP TABLE stg_rating (
    movie_id TEXT, rating NUMERIC, valid_from DATE, valid_to DATE
) ON COMMIT DROP;

\copy stg_rating_movies FROM '/workspace/data/processed/rating/movies.csv'         WITH (FORMAT csv, HEADER true)
\copy stg_rating        FROM '/workspace/data/processed/rating/rating_history.csv' WITH (FORMAT csv, HEADER true)

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM stg_rating) THEN
        RAISE EXCEPTION 'rating_history.csv is empty; keeping the current data';
    END IF;
END $$;

INSERT INTO movies (movie_id, title, release_year, netflix_id)
SELECT movie_id, title, release_year, netflix_id FROM stg_rating_movies
ON CONFLICT (movie_id) DO NOTHING;

DELETE FROM rating_history;

INSERT INTO rating_history (movie_id, rating, valid_from, valid_to)
SELECT movie_id, rating, valid_from, valid_to FROM stg_rating;

COMMIT;

SELECT count(DISTINCT movie_id)                      AS films,
       count(*)                                      AS periods,
       count(*) FILTER (WHERE valid_to = 'infinity') AS current_ratings,
       min(valid_from)                               AS first_snapshot,
       max(valid_from)                               AS latest_change
  FROM rating_history;
