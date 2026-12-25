CREATE TABLE IF NOT EXISTS movie_genres (
    movie_id TEXT NOT NULL REFERENCES movies (movie_id) ON DELETE CASCADE,
    genre    TEXT NOT NULL CHECK (genre <> ''),

    PRIMARY KEY (movie_id, genre)
);

CREATE INDEX IF NOT EXISTS movie_genres_genre_idx ON movie_genres (genre);
