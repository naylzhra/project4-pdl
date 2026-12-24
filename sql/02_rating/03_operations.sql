CREATE OR REPLACE FUNCTION rating_record(p_movie_id TEXT, p_rating NUMERIC, p_date DATE)
RETURNS daterange LANGUAGE plpgsql AS $$
DECLARE
    v_key    jsonb := jsonb_build_object('movie_id', p_movie_id);
    v_value  jsonb := jsonb_build_object('rating', p_rating);
    v_latest rating_history;
BEGIN
    IF p_movie_id IS NULL OR p_rating IS NULL OR p_date IS NULL OR NOT isfinite(p_date) THEN
        RAISE EXCEPTION 'movie, rating and a finite date are required';
    END IF;
    IF p_rating <> round(p_rating, 1) THEN
        RAISE EXCEPTION 'rating % must have at most one decimal', p_rating;
    END IF;
    PERFORM vt_lock('rating_history', v_key);

    SELECT * INTO v_latest FROM rating_history
     WHERE movie_id = p_movie_id ORDER BY valid_from DESC LIMIT 1;

    IF p_date < v_latest.valid_from
       OR (v_latest.valid_to <> 'infinity' AND p_date < v_latest.valid_to) THEN
        RAISE EXCEPTION 'observation on % precedes recorded history of % (latest period %); use vt_update to correct the past',
                        p_date, p_movie_id, v_latest.valid_period;
    END IF;

    IF v_latest.valid_to = 'infinity' THEN
        PERFORM vt_update('rating_history', v_key, p_date, 'infinity', v_value);
    ELSE
        PERFORM vt_insert('rating_history', v_key, p_date, 'infinity', v_value);
    END IF;

    RETURN (SELECT valid_period FROM rating_history
             WHERE movie_id = p_movie_id AND valid_period @> p_date);
END $$;


-- Temporal COALESCE: merge value-equivalent tuples whose periods overlap or are adjacent.
-- p_source is any table or view with movie_id, rating, valid_from and valid_to. Different
-- ratings and periods separated by a gap stay separate; the source is not modified.
--
-- 1. reach:     the latest valid_to among all earlier tuples of the same film and rating
-- 2. is_start:  a tuple starting after that reach begins a new island
-- 3. island:    running count of starts numbers the islands
-- 4. each island becomes one tuple [min(valid_from), max(valid_to))
CREATE OR REPLACE FUNCTION rating_coalesce(p_source regclass)
RETURNS TABLE (movie_id TEXT, rating NUMERIC, valid_from DATE, valid_to DATE)
LANGUAGE plpgsql STABLE AS $$
BEGIN
    RETURN QUERY EXECUTE format($q$
        WITH reached AS (
            SELECT s.movie_id, s.rating, s.valid_from, s.valid_to,
                   max(s.valid_to) OVER (PARTITION BY s.movie_id, s.rating
                                         ORDER BY s.valid_from, s.valid_to
                                         ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS reach
              FROM %s s
        ), islands AS (
            SELECT r.*, count(*) FILTER (WHERE r.reach IS NULL OR r.valid_from > r.reach)
                        OVER (PARTITION BY r.movie_id, r.rating
                              ORDER BY r.valid_from, r.valid_to
                              ROWS UNBOUNDED PRECEDING) AS island
              FROM reached r
        )
        SELECT i.movie_id::text, i.rating::numeric, min(i.valid_from), max(i.valid_to)
          FROM islands i
         GROUP BY i.movie_id, i.rating, i.island
         ORDER BY 1, 3$q$, p_source);
END $$;


-- Maximal periods within [p_from, p_to) during which a film was rated at least p_min.
-- Dropping the rating column makes neighbouring tuples (7.0 then 7.2) value-equivalent,
-- so the projection has to be coalesced again before durations are meaningful.
CREATE OR REPLACE FUNCTION rating_at_least(p_min NUMERIC, p_from DATE, p_to DATE)
RETURNS TABLE (movie_id TEXT, valid_from DATE, valid_to DATE)
LANGUAGE sql STABLE AS $$
    SELECT c.movie_id, lower(c.period), upper(c.period)
      FROM (SELECT h.movie_id, unnest(range_agg(h.valid_period * vt_period(p_from, p_to))) AS period
              FROM rating_history h
             WHERE h.rating >= p_min AND h.valid_period && vt_period(p_from, p_to)
             GROUP BY h.movie_id) c
     ORDER BY 1, 2
$$;
