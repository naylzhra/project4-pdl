\set QUIET on
BEGIN;

CREATE FUNCTION pg_temp.check(p_ok boolean, p_name TEXT) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'FAIL: %', p_name; END IF;
    RAISE NOTICE 'PASS: %', p_name;
END $$;

CREATE FUNCTION pg_temp.holds(p_relation TEXT, a daterange, b daterange) RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE v boolean;
BEGIN
    EXECUTE format('SELECT allen_%s($1, $2)', p_relation) INTO v USING a, b;
    RETURN v;
END $$;

CREATE TEMP TABLE relations (name TEXT PRIMARY KEY);
INSERT INTO relations VALUES ('before'), ('after'), ('meets'), ('met_by'), ('overlaps'), ('overlapped_by'),
                             ('starts'), ('started_by'), ('during'), ('contains'), ('finishes'),
                             ('finished_by'), ('equals');

CREATE TEMP TABLE cases (relation TEXT, a daterange, b daterange);
INSERT INTO cases VALUES
    ('before',        '[2025-01-01,2025-02-01)', '[2025-03-01,2025-04-01)'),
    ('after',         '[2025-03-01,2025-04-01)', '[2025-01-01,2025-02-01)'),
    ('meets',         '[2025-01-01,2025-02-01)', '[2025-02-01,2025-03-01)'),
    ('met_by',        '[2025-02-01,2025-03-01)', '[2025-01-01,2025-02-01)'),
    ('overlaps',      '[2025-01-01,2025-03-01)', '[2025-02-01,2025-04-01)'),
    ('overlapped_by', '[2025-02-01,2025-04-01)', '[2025-01-01,2025-03-01)'),
    ('starts',        '[2025-01-01,2025-02-01)', '[2025-01-01,2025-03-01)'),
    ('started_by',    '[2025-01-01,2025-03-01)', '[2025-01-01,2025-02-01)'),
    ('during',        '[2025-02-01,2025-03-01)', '[2025-01-01,2025-04-01)'),
    ('contains',      '[2025-01-01,2025-04-01)', '[2025-02-01,2025-03-01)'),
    ('finishes',      '[2025-02-01,2025-03-01)', '[2025-01-01,2025-03-01)'),
    ('finished_by',   '[2025-01-01,2025-03-01)', '[2025-02-01,2025-03-01)'),
    ('equals',        '[2025-01-01,2025-03-01)', '[2025-01-01,2025-03-01)'),
    ('before',        '[2025-01-01,2025-01-02)', '[2025-01-03,2025-01-04)'),
    ('meets',         '[2025-01-01,2025-01-02)', '[2025-01-02,2025-01-03)'),
    ('finished_by',   '[2025-01-01,infinity)',   '[2025-06-01,infinity)'),
    ('equals',        '[2025-01-01,infinity)',   '[2025-01-01,infinity)'),
    ('starts',        '[2025-01-01,2025-01-31]', '[2025-01-01,2025-03-01)');

\o /dev/null
SELECT pg_temp.check(
    NOT EXISTS (SELECT 1 FROM cases c JOIN relations r ON true
                 WHERE pg_temp.holds(r.name, c.a, c.b) IS DISTINCT FROM (r.name = c.relation)),
    'each fixture satisfies exactly its own predicate (13 relations, day granularity, infinity, inclusive input)');

SELECT pg_temp.check(
    NOT EXISTS (SELECT 1 FROM cases WHERE allen_relation(a, b) IS DISTINCT FROM relation),
    'allen_relation names the fixture relation');

CREATE TEMP TABLE grid AS
SELECT daterange(DATE '2025-01-01' + s, DATE '2025-01-01' + e) AS p
  FROM generate_series(0, 5) s, generate_series(1, 6) e WHERE s < e
UNION ALL
SELECT daterange(DATE '2025-01-01' + s, 'infinity') FROM generate_series(0, 5) s;

CREATE TEMP TABLE grid_check AS
SELECT x.p AS a, y.p AS b, allen_relation(x.p, y.p) AS rel,
       (SELECT count(*) FROM relations r WHERE pg_temp.holds(r.name, x.p, y.p)) AS n_true,
       (SELECT min(r.name) FROM relations r WHERE pg_temp.holds(r.name, x.p, y.p)) AS which
  FROM grid x, grid y;

SELECT pg_temp.check((SELECT bool_and(n_true = 1) FROM grid_check),
                     'exhaustive: exactly one of the 13 predicates holds for every pair of intervals');
SELECT pg_temp.check((SELECT bool_and(which = rel) FROM grid_check),
                     'exhaustive: allen_relation agrees with the predicate that holds');
SELECT pg_temp.check((SELECT count(DISTINCT rel) = 13 FROM grid_check),
                     'exhaustive: the grid produces all 13 relations');
SELECT pg_temp.check(
    (SELECT bool_and(allen_relation(b, a) = allen_inverse(rel)) FROM grid_check),
    'inverse: relation(b, a) is the inverse of relation(a, b)');
SELECT pg_temp.check(
    (SELECT bool_and((a << b) = (rel IN ('before', 'meets'))
                 AND (a >> b) = (rel IN ('after', 'met_by'))
                 AND (a -|- b) = (rel IN ('meets', 'met_by'))
                 AND (a && b) = (rel NOT IN ('before', 'after', 'meets', 'met_by'))
                 AND (a <@ b) = (rel IN ('starts', 'during', 'finishes', 'equals'))
                 AND (a @> b) = (rel IN ('started_by', 'contains', 'finished_by', 'equals')))
       FROM grid_check),
    'consistent with PostgreSQL range operators << >> -|- && <@ @>');
SELECT pg_temp.check(
    allen_relation('empty', '[2025-01-01,2025-02-01)') IS NULL
    AND allen_relation('[2025-01-01,)', '[2025-01-01,2025-02-01)') IS NULL,
    'empty or unbounded ranges have no relation');

INSERT INTO movies (movie_id, title, release_year) VALUES
    ('tt99999971', 'Availability Fixture A', 2020),
    ('tt99999972', 'Availability Fixture B', 2020),
    ('tt99999973', 'Availability Fixture C', 2020),
    ('tt99999974', 'Availability Fixture D', 2020);
INSERT INTO availability_history (movie_id, valid_from, valid_to) VALUES
    ('tt99999971', '2024-06-01', '2025-01-15'),
    ('tt99999971', '2025-03-01', 'infinity'),
    ('tt99999972', '2025-01-10', '2025-01-20'),
    ('tt99999973', '2024-01-01', '2025-02-01'),
    ('tt99999974', '2025-02-01', '2025-05-01');

CREATE FUNCTION pg_temp.in_period(p_from DATE, p_to DATE) RETURNS text LANGUAGE sql AS $$
    SELECT coalesce(string_agg(concat_ws(' ', right(movie_id, 2), daterange(available_from, available_to),
                                         days_available, relation), '; ' ORDER BY movie_id, valid_from), '(none)')
      FROM availability_in_period(p_from, p_to) WHERE movie_id LIKE 'tt9999997_'
$$;

SELECT pg_temp.check(
    pg_temp.in_period('2025-01-01', '2025-02-01')
    = '71 [2025-01-01,2025-01-15) 14 overlaps; 72 [2025-01-10,2025-01-20) 10 during; 73 [2025-01-01,2025-02-01) 31 finished_by',
    'availability_in_period clips to the window and labels the Allen relation');
SELECT pg_temp.check(
    pg_temp.in_period('2025-02-01', '2025-03-01') = '74 [2025-02-01,2025-03-01) 28 started_by',
    'closed-open: a film removed on 2025-02-01 or added on 2025-03-01 is not in February');
SELECT pg_temp.check(
    pg_temp.in_period('2025-04-01', 'infinity')
    = '71 [2025-04-01,infinity) finished_by; 74 [2025-04-01,2025-05-01) 30 overlaps',
    'open-ended window keeps films that are still available, without a day count');
SELECT pg_temp.check(
    (SELECT string_agg(right(movie_id, 2), ' ' ORDER BY movie_id)
       FROM availability_throughout('2025-01-01', '2025-02-01') WHERE movie_id LIKE 'tt9999997_') = '73',
    'availability_throughout keeps only films available on every day of the window');
SELECT pg_temp.check(
    (SELECT string_agg(right(movie_id, 2), ' ' ORDER BY movie_id)
       FROM availability_on('2025-01-14') WHERE movie_id LIKE 'tt9999997_') = '71 72 73'
    AND (SELECT string_agg(right(movie_id, 2), ' ' ORDER BY movie_id)
           FROM availability_on('2025-01-15') WHERE movie_id LIKE 'tt9999997_') = '72 73',
    'availability_on: valid_to is the first day a film is no longer available');
SELECT pg_temp.check(
    (SELECT string_agg(relation, ' ' ORDER BY period_a) FROM availability_relations('tt99999971', 'tt99999974'))
    = 'before overlapped_by'
    AND (SELECT string_agg(relation, ' ') FROM availability_relations('tt99999973', 'tt99999974')) = 'meets',
    'availability_relations compares every period of two films');

DO $$
BEGIN
    PERFORM * FROM availability_in_period('2025-02-01', '2025-02-01');
    RAISE EXCEPTION 'FAIL: empty window accepted';
EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL:%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS: empty window is rejected';
END $$;

SELECT vt_delete('availability_history', '{"movie_id":"tt99999973"}', '2024-07-01', '2024-08-01');
SELECT vt_insert('availability_history', '{"movie_id":"tt99999972"}', '2025-01-20', '2025-02-01');
SELECT pg_temp.check(
    (SELECT string_agg(relation, ' ' ORDER BY period_a) FROM availability_relations('tt99999973', 'tt99999972'))
    = 'before finished_by',
    'relations follow the table after temporal DELETE and INSERT');
\o
ROLLBACK;
\echo 'All availability tests passed.'
