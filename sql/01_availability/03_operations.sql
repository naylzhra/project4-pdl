CREATE OR REPLACE FUNCTION availability_in_period(p_from DATE, p_to DATE)
RETURNS TABLE (movie_id TEXT, valid_from DATE, valid_to DATE,
               available_from DATE, available_to DATE, days_available INTEGER, relation TEXT)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    v_window daterange := vt_period(p_from, p_to);
BEGIN
    RETURN QUERY
    SELECT h.movie_id, h.valid_from, h.valid_to,
           lower(h.valid_period * v_window),
           upper(h.valid_period * v_window),
           CASE WHEN isfinite(upper(h.valid_period * v_window))
                THEN upper(h.valid_period * v_window) - lower(h.valid_period * v_window) END,
           allen_relation(h.valid_period, v_window)
      FROM availability_history h
     WHERE h.valid_period && v_window
     ORDER BY h.movie_id, h.valid_from;
END $$;

CREATE OR REPLACE FUNCTION availability_throughout(p_from DATE, p_to DATE)
RETURNS TABLE (movie_id TEXT, valid_from DATE, valid_to DATE, relation TEXT)
LANGUAGE sql STABLE AS $$
    SELECT a.movie_id, a.valid_from, a.valid_to, a.relation
      FROM availability_in_period(p_from, p_to) a
     WHERE a.relation IN ('equals', 'contains', 'started_by', 'finished_by')
$$;

CREATE OR REPLACE FUNCTION availability_on(p_date DATE)
RETURNS TABLE (movie_id TEXT, valid_from DATE, valid_to DATE)
LANGUAGE sql STABLE AS $$
    SELECT h.movie_id, h.valid_from, h.valid_to
      FROM availability_history h
     WHERE h.valid_period @> p_date
     ORDER BY h.movie_id
$$;

CREATE OR REPLACE FUNCTION availability_relations(p_movie_a TEXT, p_movie_b TEXT)
RETURNS TABLE (period_a daterange, period_b daterange, relation TEXT)
LANGUAGE sql STABLE AS $$
    SELECT a.valid_period, b.valid_period, allen_relation(a.valid_period, b.valid_period)
      FROM availability_history a
      JOIN availability_history b ON b.movie_id = p_movie_b
     WHERE a.movie_id = p_movie_a
     ORDER BY a.valid_from, b.valid_from
$$;
