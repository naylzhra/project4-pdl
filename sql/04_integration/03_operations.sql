-- Temporal integration operations for availability, rating and popularity.

-- Temporal JOIN: intersect all three histories, clip to the requested window,
-- and coalesce periods with the same rating/rank.
CREATE OR REPLACE FUNCTION integration_temporal_join(
    p_from DATE,
    p_to DATE,
    p_min_rating NUMERIC DEFAULT 1,
    p_max_rank INTEGER DEFAULT 10
)
RETURNS TABLE (
    movie_id TEXT,
    valid_from DATE,
    valid_to DATE,
    rating NUMERIC,
    rank SMALLINT
)
LANGUAGE plpgsql STABLE AS $$
BEGIN
    IF p_min_rating IS NULL OR p_min_rating NOT BETWEEN 1 AND 10 THEN
        RAISE EXCEPTION 'Minimum rating must be between 1 and 10';
    END IF;
    IF p_max_rank IS NULL OR p_max_rank NOT BETWEEN 1 AND 10 THEN
        RAISE EXCEPTION 'Maximum rank must be between 1 and 10';
    END IF;

    RETURN QUERY
    WITH requested AS (
        SELECT vt_period(p_from, p_to) AS period
    ), intersections AS (
        SELECT a.movie_id,
               a.valid_period * r.valid_period * p.valid_period * w.period AS period,
               r.rating,
               p.rank
        FROM availability_history a
        JOIN rating_history r USING (movie_id)
        JOIN popularity_history p USING (movie_id)
        CROSS JOIN requested w
        WHERE r.rating >= p_min_rating
        AND p.rank <= p_max_rank
        AND a.valid_period && w.period
        AND r.valid_period && w.period
        AND p.valid_period && w.period
    ), coalesced AS (
        SELECT i.movie_id, i.rating, i.rank, range_agg(i.period) AS periods
        FROM intersections i
        GROUP BY i.movie_id, i.rating, i.rank
    )
    SELECT c.movie_id, lower(x.period), upper(x.period), c.rating, c.rank
    FROM coalesced c
    CROSS JOIN LATERAL unnest(c.periods) AS x(period)
    ORDER BY c.movie_id, lower(x.period), c.rank, c.rating;
END;
$$;


-- Temporal UNION: normalize the three histories to (movie_id, period, source),
-- merge overlapping/adjacent coverage, and split at source boundaries.
-- The source array identifies every source that covers each exact period.
CREATE OR REPLACE FUNCTION integration_temporal_union(p_from DATE, p_to DATE)
RETURNS TABLE (
    movie_id TEXT,
    valid_from DATE,
    valid_to DATE,
    sources TEXT[]
)
LANGUAGE sql STABLE AS $$
    WITH requested AS (
        SELECT vt_period(p_from, p_to) AS period
    ), source_periods AS (
        SELECT a.movie_id, a.valid_period * w.period AS period, 'availability'::TEXT AS source
        FROM availability_history a
        CROSS JOIN requested w
        WHERE a.valid_period && w.period
        UNION

        SELECT r.movie_id, r.valid_period * w.period, 'rating'::TEXT
        FROM rating_history r
        CROSS JOIN requested w
        WHERE r.valid_period && w.period
        UNION

        SELECT p.movie_id, p.valid_period * w.period, 'popularity'::TEXT
        FROM popularity_history p
        CROSS JOIN requested w
        WHERE p.valid_period && w.period
    ), merged AS (
        SELECT s.movie_id, range_agg(s.period) AS periods
        FROM source_periods s
        GROUP BY s.movie_id
    ), parts AS (
        SELECT m.movie_id, x.period
        FROM merged m
        CROSS JOIN LATERAL unnest(m.periods) AS x(period)
    ), boundaries AS (
        SELECT movie_id, lower(period) AS boundary
        FROM source_periods
        UNION
        SELECT movie_id, upper(period)
        FROM source_periods
    ), atomic AS (
        SELECT movie_id,
               daterange(
                   boundary,
                   lead(boundary) OVER (
                       PARTITION BY movie_id ORDER BY boundary
                   ),
                   '[)'
               ) AS period
        FROM boundaries
    ), exact_parts AS (
        SELECT p.movie_id, p.period * a.period AS period
        FROM parts p
        JOIN atomic a USING (movie_id)
        WHERE p.period && a.period
    )
    SELECT p.movie_id,
           lower(p.period),
           upper(p.period),
           ARRAY(
                SELECT s.source
                FROM source_periods s
                WHERE s.movie_id = p.movie_id
                AND s.period @> p.period
                GROUP BY s.source
                ORDER BY s.source
           )
      FROM exact_parts p
     ORDER BY p.movie_id, lower(p.period);
$$;


-- Temporal SET DIFFERENCE: availability periods minus periods that are
-- simultaneously rated at least p_min_rating and ranked at most p_max_rank.
CREATE OR REPLACE FUNCTION integration_set_difference(
    p_from DATE,
    p_to DATE,
    p_min_rating NUMERIC DEFAULT 1,
    p_max_rank INTEGER DEFAULT 10
)
RETURNS TABLE (
    movie_id TEXT,
    valid_from DATE,
    valid_to DATE
)
LANGUAGE plpgsql STABLE AS $$
BEGIN
    IF p_min_rating IS NULL OR p_min_rating NOT BETWEEN 1 AND 10 THEN
        RAISE EXCEPTION 'Minimum rating must be between 1 and 10';
    END IF;
    IF p_max_rank IS NULL OR p_max_rank NOT BETWEEN 1 AND 10 THEN
        RAISE EXCEPTION 'Maximum rank must be between 1 and 10';
    END IF;

    RETURN QUERY
    WITH requested AS (
        SELECT vt_period(p_from, p_to) AS period
    ), availability AS (
        SELECT a.movie_id, a.valid_period * w.period AS period
        FROM availability_history a
        CROSS JOIN requested w
        WHERE a.valid_period && w.period
    ), qualified AS (
        SELECT r.movie_id,
            range_agg(r.valid_period * p.valid_period * w.period) AS periods
        FROM rating_history r
        JOIN popularity_history p USING (movie_id)
        CROSS JOIN requested w
        WHERE r.rating >= p_min_rating
        AND p.rank <= p_max_rank
        AND r.valid_period && p.valid_period
        AND r.valid_period && w.period
        AND p.valid_period && w.period
        GROUP BY r.movie_id
    ), remaining AS (
        SELECT a.movie_id,
            CASE
                WHEN q.periods IS NULL THEN datemultirange(a.period)
                ELSE datemultirange(a.period) - q.periods
            END AS pieces
        FROM availability a
        LEFT JOIN qualified q USING (movie_id)
    )
    SELECT r.movie_id, lower(x.period), upper(x.period)
    FROM remaining r
    CROSS JOIN LATERAL unnest(r.pieces) AS x(period)
    ORDER BY r.movie_id, lower(x.period);
END;
$$;
