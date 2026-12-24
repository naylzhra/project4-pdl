CREATE TABLE IF NOT EXISTS rating_history (
    movie_id     TEXT NOT NULL REFERENCES movies (movie_id) ON DELETE CASCADE,
    rating       NUMERIC(3,1) NOT NULL,
    valid_from   DATE NOT NULL,
    valid_to     DATE NOT NULL DEFAULT 'infinity',
    valid_period DATERANGE GENERATED ALWAYS AS (daterange(valid_from, valid_to, '[)')) STORED,

    CONSTRAINT rating_valid_value    CHECK (rating BETWEEN 1 AND 10),
    CONSTRAINT rating_valid_interval CHECK (valid_from < valid_to AND valid_from <> '-infinity'),
    CONSTRAINT rating_pk             PRIMARY KEY (movie_id, valid_period WITHOUT OVERLAPS),
    CONSTRAINT rating_coalesced      EXCLUDE USING gist (movie_id WITH =, rating WITH =, valid_period WITH -|-)
                                     DEFERRABLE INITIALLY DEFERRED
);

CREATE INDEX IF NOT EXISTS rating_period_idx ON rating_history USING gist (valid_period);
