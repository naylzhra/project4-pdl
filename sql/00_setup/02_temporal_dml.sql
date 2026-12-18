CREATE OR REPLACE FUNCTION vt_period(p_from DATE, p_to DATE)
RETURNS daterange LANGUAGE plpgsql IMMUTABLE AS $$
BEGIN
    IF p_from IS NULL OR p_to IS NULL THEN
        RAISE EXCEPTION 'valid_from and valid_to must not be NULL (use ''infinity'' for an open period)';
    END IF;
    IF p_from = '-infinity' THEN
        RAISE EXCEPTION 'valid_from must be a real date';
    END IF;
    IF p_from >= p_to THEN
        RAISE EXCEPTION 'empty period [%, %): valid_from must be before valid_to', p_from, p_to;
    END IF;
    RETURN daterange(p_from, p_to, '[)');
END $$;


CREATE OR REPLACE FUNCTION vt_meta(p_table regclass, p_key jsonb, p_values jsonb,
                                   OUT key_cols text[], OUT value_cols text[], OUT all_cols text[])
LANGUAGE plpgsql STABLE AS $$
DECLARE
    v_bad text[];
BEGIN
    SELECT array_agg(attname::text ORDER BY attnum) INTO all_cols
      FROM pg_attribute
     WHERE attrelid = p_table AND attnum > 0 AND NOT attisdropped
       AND attgenerated = '' AND attidentity = '';

    IF NOT all_cols @> ARRAY['valid_from', 'valid_to'] THEN
        RAISE EXCEPTION '% is not a valid-time table (needs valid_from and valid_to)', p_table;
    END IF;
    IF p_key IS NULL OR jsonb_typeof(p_key) <> 'object' OR p_key = '{}' THEN
        RAISE EXCEPTION 'key must be a non-empty JSON object, e.g. {"movie_id": "tt0111161"}';
    END IF;
    IF p_values IS NOT NULL AND jsonb_typeof(p_values) <> 'object' THEN
        RAISE EXCEPTION 'values must be a JSON object';
    END IF;

    SELECT array_agg(k ORDER BY k) INTO key_cols FROM jsonb_object_keys(p_key) k;
    value_cols := ARRAY(SELECT c FROM unnest(all_cols) WITH ORDINALITY u(c, i)
                         WHERE c <> ALL (key_cols || ARRAY['valid_from', 'valid_to']) ORDER BY i);

    SELECT array_agg(k) INTO v_bad FROM jsonb_each(p_key) e(k, v)
     WHERE k <> ALL (all_cols) OR k IN ('valid_from', 'valid_to') OR v = 'null';
    IF v_bad IS NOT NULL THEN
        RAISE EXCEPTION 'invalid or NULL key column(s) % for %', v_bad, p_table;
    END IF;

    SELECT array_agg(k) INTO v_bad FROM jsonb_object_keys(coalesce(p_values, '{}')) k
     WHERE k <> ALL (value_cols);
    IF v_bad IS NOT NULL THEN
        RAISE EXCEPTION 'invalid value column(s) % for % (allowed: %)', v_bad, p_table, value_cols;
    END IF;
END $$;


CREATE OR REPLACE FUNCTION vt_key_match(p_table regclass, p_key_cols text[], p_alias text, p_param int)
RETURNS text LANGUAGE sql STABLE AS $$
    SELECT string_agg(format('%I.%I = (jsonb_populate_record(NULL::%s, $%s)).%I',
                             p_alias, c, p_table, p_param, c), ' AND ')
      FROM unnest(p_key_cols) c
$$;


CREATE OR REPLACE FUNCTION vt_values_equal(p_value_cols text[], p_left text, p_right text)
RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE WHEN cardinality(p_value_cols) = 0 THEN 'true'
           ELSE format('ROW(%s) IS NOT DISTINCT FROM ROW(%s)',
                       (SELECT string_agg(format('%s.%I', p_left, c), ', ') FROM unnest(p_value_cols) c),
                       (SELECT string_agg(format('%s.%I', p_right, c), ', ') FROM unnest(p_value_cols) c))
           END
$$;


CREATE OR REPLACE FUNCTION vt_lock(p_table regclass, p_key jsonb)
RETURNS void LANGUAGE sql AS $$
    SELECT pg_advisory_xact_lock(hashtextextended(p_table::text || p_key::text, 0))
$$;


CREATE OR REPLACE FUNCTION vt_put(p_table regclass, p_cols text[], p_row jsonb, p_period daterange)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    v_list text := (SELECT string_agg(format('%I', c), ', ') FROM unnest(p_cols) c);
BEGIN
    EXECUTE format('INSERT INTO %s (%s) SELECT %s FROM jsonb_populate_record(NULL::%s, $1)',
                   p_table, v_list, v_list, p_table)
      USING p_row || jsonb_build_object('valid_from', lower(p_period), 'valid_to', upper(p_period));
END $$;


CREATE OR REPLACE FUNCTION vt_coalesce(p_table regclass, p_key jsonb)
RETURNS integer LANGUAGE plpgsql AS $$
DECLARE
    m      record;
    v_a    DATE;
    v_b    DATE;
    v_end  DATE;
    v_n    integer := 0;
BEGIN
    SELECT * INTO m FROM vt_meta(p_table, p_key, '{}');
    PERFORM vt_lock(p_table, p_key);
    LOOP
        EXECUTE format('SELECT a.valid_from, b.valid_from, b.valid_to
                          FROM %1$s a JOIN %1$s b ON b.valid_from = a.valid_to
                         WHERE %2$s AND %3$s AND %4$s
                         ORDER BY a.valid_from LIMIT 1',
                       p_table,
                       vt_key_match(p_table, m.key_cols, 'a', 1),
                       vt_key_match(p_table, m.key_cols, 'b', 1),
                       vt_values_equal(m.value_cols, 'a', 'b'))
           INTO v_a, v_b, v_end USING p_key;
        EXIT WHEN v_a IS NULL;
        EXECUTE format('DELETE FROM %s t WHERE %s AND t.valid_from = $2',
                       p_table, vt_key_match(p_table, m.key_cols, 't', 1))
          USING p_key, v_b;
        EXECUTE format('UPDATE %s t SET valid_to = $3 WHERE %s AND t.valid_from = $2',
                       p_table, vt_key_match(p_table, m.key_cols, 't', 1))
          USING p_key, v_a, v_end;
        v_n := v_n + 1;
    END LOOP;
    RETURN v_n;
END $$;


CREATE OR REPLACE FUNCTION vt_insert(p_table regclass, p_key jsonb, p_from DATE,
                                     p_to DATE DEFAULT 'infinity', p_values jsonb DEFAULT '{}')
RETURNS daterange LANGUAGE plpgsql AS $$
DECLARE
    m          record;
    v_new      daterange := vt_period(p_from, p_to);
    v_key      text;
    v_same     text;
    v_conflict daterange;
    v_merged   daterange;
BEGIN
    p_values := coalesce(p_values, '{}');
    SELECT * INTO m FROM vt_meta(p_table, p_key, p_values);
    PERFORM vt_lock(p_table, p_key);

    v_key  := vt_key_match(p_table, m.key_cols, 't', 1);
    v_same := vt_values_equal(m.value_cols, 't', format('(jsonb_populate_record(NULL::%s, $2))', p_table));

    EXECUTE format('SELECT t.valid_period FROM %s t WHERE %s AND t.valid_period && $3 AND NOT (%s) LIMIT 1',
                   p_table, v_key, v_same)
       INTO v_conflict USING p_key, p_values, v_new;
    IF v_conflict IS NOT NULL THEN
        RAISE EXCEPTION '% overlaps stored period % of % with different values; use vt_update',
                        v_new, v_conflict, p_key
              USING ERRCODE = 'exclusion_violation';
    END IF;

    EXECUTE format('SELECT range_merge(range_agg(t.valid_period) + datemultirange($3))
                      FROM %s t
                     WHERE %s AND (t.valid_period && $3 OR t.valid_period -|- $3) AND %s',
                   p_table, v_key, v_same)
       INTO v_merged USING p_key, p_values, v_new;
    v_merged := coalesce(v_merged, v_new);

    EXECUTE format('DELETE FROM %s t WHERE %s AND t.valid_period <@ $3 AND %s', p_table, v_key, v_same)
      USING p_key, p_values, v_merged;
    PERFORM vt_put(p_table, m.all_cols, p_key || p_values, v_merged);
    RETURN v_merged;
END $$;


CREATE OR REPLACE FUNCTION vt_apply(p_table regclass, p_key jsonb, p_from DATE, p_to DATE, p_values jsonb)
RETURNS integer LANGUAGE plpgsql AS $$
DECLARE
    m       record;
    v_range daterange := vt_period(p_from, p_to);
    v_rows  jsonb;
    r       jsonb;
    v_old   daterange;
    v_piece daterange;
BEGIN
    SELECT * INTO m FROM vt_meta(p_table, p_key, p_values);
    PERFORM vt_lock(p_table, p_key);

    EXECUTE format('WITH d AS (DELETE FROM %s t WHERE %s AND t.valid_period && $2 RETURNING t.*)
                    SELECT coalesce(jsonb_agg(to_jsonb(d) - ''valid_period''), ''[]'') FROM d',
                   p_table, vt_key_match(p_table, m.key_cols, 't', 1))
       INTO v_rows USING p_key, v_range;

    FOR r IN SELECT * FROM jsonb_array_elements(v_rows) LOOP
        v_old := daterange((r->>'valid_from')::date, (r->>'valid_to')::date, '[)');
        FOR v_piece IN SELECT unnest(datemultirange(v_old) - datemultirange(v_range)) LOOP
            PERFORM vt_put(p_table, m.all_cols, r, v_piece);
        END LOOP;
        IF p_values IS NOT NULL THEN
            PERFORM vt_put(p_table, m.all_cols, r || p_values, v_old * v_range);
        END IF;
    END LOOP;

    IF p_values IS NOT NULL THEN
        PERFORM vt_coalesce(p_table, p_key);
    END IF;
    RETURN jsonb_array_length(v_rows);
END $$;


CREATE OR REPLACE FUNCTION vt_update(p_table regclass, p_key jsonb, p_from DATE, p_to DATE, p_values jsonb)
RETURNS integer LANGUAGE plpgsql AS $$
BEGIN
    IF p_values IS NULL OR p_values = '{}' THEN
        RAISE EXCEPTION 'vt_update needs at least one value column to change';
    END IF;
    RETURN vt_apply(p_table, p_key, p_from, p_to, p_values);
END $$;


CREATE OR REPLACE FUNCTION vt_delete(p_table regclass, p_key jsonb, p_from DATE, p_to DATE DEFAULT 'infinity')
RETURNS integer LANGUAGE plpgsql AS $$
BEGIN
    RETURN vt_apply(p_table, p_key, p_from, p_to, NULL);
END $$;
