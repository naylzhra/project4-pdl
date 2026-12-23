-- Member 3: nationwide weekly Netflix US Films Top 10.
-- A tuple represents a rank valid during a finite half-open date interval.
CREATE TABLE IF NOT EXISTS popularity_history (
    movie_id     TEXT NOT NULL REFERENCES movies (movie_id) ON DELETE CASCADE,
    rank         SMALLINT NOT NULL,
    valid_from   DATE NOT NULL,
    valid_to     DATE NOT NULL,
    valid_period DATERANGE GENERATED ALWAYS AS (daterange(valid_from, valid_to, '[)')) STORED,

    CONSTRAINT popularity_valid_rank CHECK (rank BETWEEN 1 AND 10),
    CONSTRAINT popularity_valid_interval CHECK (
        isfinite(valid_from) AND isfinite(valid_to) AND valid_from < valid_to
    ),
    CONSTRAINT popularity_pk PRIMARY KEY (movie_id, valid_period WITHOUT OVERLAPS),
    -- One rank can belong to at most one movie at any given date in the US chart.
    CONSTRAINT popularity_unique_rank EXCLUDE USING gist (rank WITH =, valid_period WITH &&)
);

CREATE INDEX IF NOT EXISTS popularity_period_idx ON popularity_history USING gist (valid_period);
