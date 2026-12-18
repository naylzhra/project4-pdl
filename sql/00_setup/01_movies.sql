CREATE TABLE IF NOT EXISTS movies (
    movie_id     TEXT PRIMARY KEY CHECK (movie_id ~ '^tt[0-9]{7,}$'),
    title        TEXT NOT NULL,
    release_year SMALLINT CHECK (release_year BETWEEN 1870 AND 2100),
    netflix_id   BIGINT UNIQUE
);
