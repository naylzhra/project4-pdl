-- Selection: retain tuples with rank <= p_max_rank and intersect validity
-- with the requested half-open interval. No surviving tuple is extended.
CREATE OR REPLACE FUNCTION popularity_selection(
    p_from DATE, p_to DATE, p_max_rank INTEGER DEFAULT 10
)
RETURNS TABLE (movie_id TEXT, rank SMALLINT, valid_from DATE, valid_to DATE)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    window_period daterange := vt_period(p_from, p_to);
BEGIN
    IF NOT isfinite(p_from) OR NOT isfinite(p_to) THEN
        RAISE EXCEPTION 'Selection requires finite bounds';
    END IF;
    IF p_max_rank IS NULL OR p_max_rank NOT BETWEEN 1 AND 10 THEN
        RAISE EXCEPTION 'Maximum rank must be between 1 and 10';
    END IF;
    RETURN QUERY
    SELECT h.movie_id, h.rank,
           lower(h.valid_period * window_period),
           upper(h.valid_period * window_period)
      FROM popularity_history h
     WHERE h.rank <= p_max_rank AND h.valid_period && window_period;
END;
$$;

-- Temporal projection: drop rank, keep membership + valid time.
-- range_agg builds a multirange, merging adjacent/overlapping periods for
-- the same movie. Unnest returns each maximal connected membership period.
CREATE OR REPLACE FUNCTION popularity_projection(
    p_from DATE, p_to DATE, p_max_rank INTEGER DEFAULT 10
)
RETURNS TABLE (movie_id TEXT, valid_from DATE, valid_to DATE)
LANGUAGE sql STABLE AS $$
    SELECT g.movie_id, lower(r.period), upper(r.period)
    FROM (
        SELECT s.movie_id, range_agg(daterange(s.valid_from, s.valid_to, '[)')) AS periods
        FROM popularity_selection(p_from, p_to, p_max_rank) s
        GROUP BY s.movie_id
    ) g
    CROSS JOIN LATERAL unnest(g.periods) AS r(period)
$$;

-- Timeslice: conventional (non-temporal) relation of movie_id and rank
-- for a single point in valid time. It is not a daily Netflix chart.
CREATE OR REPLACE FUNCTION popularity_timeslice(p_at DATE)
RETURNS TABLE (movie_id TEXT, rank SMALLINT)
LANGUAGE sql STABLE AS $$
    SELECT h.movie_id, h.rank
    FROM popularity_history h
    WHERE h.valid_period @> p_at
$$;

-- Popularity comparison across a finite interval. Duration-weighted average
-- rank avoids bias when same-rank weeks were stored as coalesced intervals.
CREATE OR REPLACE FUNCTION popularity_top_period(p_from DATE, p_to DATE)
RETURNS TABLE (
    movie_id TEXT, best_rank SMALLINT, days_at_number_one BIGINT,
    days_in_top10 BIGINT, average_rank NUMERIC
)
LANGUAGE sql STABLE AS $$
    SELECT s.movie_id,
           min(s.rank),
           coalesce(sum(s.valid_to - s.valid_from) FILTER (WHERE s.rank = 1), 0),
           sum(s.valid_to - s.valid_from),
           round(sum(s.rank::numeric * (s.valid_to - s.valid_from))
                 / sum(s.valid_to - s.valid_from), 2)
    FROM popularity_selection(p_from, p_to, 10) s
    GROUP BY s.movie_id
$$;
