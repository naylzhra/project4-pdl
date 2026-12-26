CREATE OR REPLACE FUNCTION allen_before(a daterange, b daterange)
RETURNS boolean LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
    SELECT upper(a) < lower(b)
$$;

CREATE OR REPLACE FUNCTION allen_after(a daterange, b daterange)
RETURNS boolean LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
    SELECT allen_before(b, a)
$$;

CREATE OR REPLACE FUNCTION allen_meets(a daterange, b daterange)
RETURNS boolean LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
    SELECT upper(a) = lower(b)
$$;

CREATE OR REPLACE FUNCTION allen_met_by(a daterange, b daterange)
RETURNS boolean LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
    SELECT allen_meets(b, a)
$$;

CREATE OR REPLACE FUNCTION allen_overlaps(a daterange, b daterange)
RETURNS boolean LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
    SELECT lower(a) < lower(b) AND lower(b) < upper(a) AND upper(a) < upper(b)
$$;

CREATE OR REPLACE FUNCTION allen_overlapped_by(a daterange, b daterange)
RETURNS boolean LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
    SELECT allen_overlaps(b, a)
$$;

CREATE OR REPLACE FUNCTION allen_starts(a daterange, b daterange)
RETURNS boolean LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
    SELECT lower(a) = lower(b) AND upper(a) < upper(b)
$$;

CREATE OR REPLACE FUNCTION allen_started_by(a daterange, b daterange)
RETURNS boolean LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
    SELECT allen_starts(b, a)
$$;

CREATE OR REPLACE FUNCTION allen_during(a daterange, b daterange)
RETURNS boolean LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
    SELECT lower(a) > lower(b) AND upper(a) < upper(b)
$$;

CREATE OR REPLACE FUNCTION allen_contains(a daterange, b daterange)
RETURNS boolean LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
    SELECT allen_during(b, a)
$$;

CREATE OR REPLACE FUNCTION allen_finishes(a daterange, b daterange)
RETURNS boolean LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
    SELECT lower(a) > lower(b) AND upper(a) = upper(b)
$$;

CREATE OR REPLACE FUNCTION allen_finished_by(a daterange, b daterange)
RETURNS boolean LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
    SELECT allen_finishes(b, a)
$$;

CREATE OR REPLACE FUNCTION allen_equals(a daterange, b daterange)
RETURNS boolean LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
    SELECT lower(a) = lower(b) AND upper(a) = upper(b)
$$;

CREATE OR REPLACE FUNCTION allen_relation(a daterange, b daterange)
RETURNS text LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
    SELECT CASE
        WHEN isempty(a) OR isempty(b) OR lower_inf(a) OR lower_inf(b)
          OR upper_inf(a) OR upper_inf(b)                         THEN NULL
        WHEN upper(a) <  lower(b)                                 THEN 'before'
        WHEN upper(b) <  lower(a)                                 THEN 'after'
        WHEN upper(a) =  lower(b)                                 THEN 'meets'
        WHEN upper(b) =  lower(a)                                 THEN 'met_by'
        WHEN lower(a) =  lower(b) AND upper(a) =  upper(b)        THEN 'equals'
        WHEN lower(a) =  lower(b) AND upper(a) <  upper(b)        THEN 'starts'
        WHEN lower(a) =  lower(b)                                 THEN 'started_by'
        WHEN upper(a) =  upper(b) AND lower(a) >  lower(b)        THEN 'finishes'
        WHEN upper(a) =  upper(b)                                 THEN 'finished_by'
        WHEN lower(a) >  lower(b) AND upper(a) <  upper(b)        THEN 'during'
        WHEN lower(a) <  lower(b) AND upper(a) >  upper(b)        THEN 'contains'
        WHEN lower(a) <  lower(b)                                 THEN 'overlaps'
        ELSE                                                           'overlapped_by'
    END
$$;

CREATE OR REPLACE FUNCTION allen_inverse(p_relation text)
RETURNS text LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
    SELECT CASE p_relation
        WHEN 'before'        THEN 'after'
        WHEN 'after'         THEN 'before'
        WHEN 'meets'         THEN 'met_by'
        WHEN 'met_by'        THEN 'meets'
        WHEN 'overlaps'      THEN 'overlapped_by'
        WHEN 'overlapped_by' THEN 'overlaps'
        WHEN 'starts'        THEN 'started_by'
        WHEN 'started_by'    THEN 'starts'
        WHEN 'during'        THEN 'contains'
        WHEN 'contains'      THEN 'during'
        WHEN 'finishes'      THEN 'finished_by'
        WHEN 'finished_by'   THEN 'finishes'
        WHEN 'equals'        THEN 'equals'
    END
$$;
