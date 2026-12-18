CREATE TABLE IF NOT EXISTS availability_history (
    movie_id     TEXT NOT NULL REFERENCES movies (movie_id) ON DELETE CASCADE,
    valid_from   DATE NOT NULL,
    valid_to     DATE NOT NULL DEFAULT 'infinity',
    valid_period DATERANGE GENERATED ALWAYS AS (daterange(valid_from, valid_to, '[)')) STORED,

    CONSTRAINT availability_valid_interval CHECK (valid_from < valid_to AND valid_from <> '-infinity'),
    CONSTRAINT availability_pk             PRIMARY KEY (movie_id, valid_period WITHOUT OVERLAPS),
    CONSTRAINT availability_coalesced      EXCLUDE USING gist (movie_id WITH =, valid_period WITH -|-)
                                           DEFERRABLE INITIALLY DEFERRED
);

CREATE INDEX IF NOT EXISTS availability_period_idx ON availability_history USING gist (valid_period);
