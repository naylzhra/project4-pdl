BEGIN;

CREATE TEMP TABLE stg_movie_genres (
    movie_id TEXT,
    genre    TEXT
) ON COMMIT DROP;

\copy stg_movie_genres FROM '/workspace/data/processed/integration/movie_genres.csv' WITH (FORMAT csv, HEADER true)

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM stg_movie_genres) THEN
        RAISE EXCEPTION 'movie_genres.csv is empty';
    END IF;
END;
$$;

DELETE FROM movie_genres;
INSERT INTO movie_genres (movie_id, genre)
SELECT movie_id, genre FROM stg_movie_genres;

COMMIT;

SELECT count(*) AS mappings,
       count(DISTINCT movie_id) AS films,
       count(DISTINCT genre) AS genres
FROM movie_genres;
