\echo '1. Film yang tersedia pada 1 Januari 2022 (timeslice)'
SELECT m.title, m.release_year, a.valid_from, a.valid_to
  FROM availability_on('2022-01-01') a
  JOIN movies m USING (movie_id)
 ORDER BY m.title
 LIMIT 10;

\echo '2. Film yang tersedia pada periode Januari-Maret 2019, dikelompokkan menurut relasi Allen terhadap periode itu'
SELECT p.relation,
       count(*)                        AS jumlah_film,
       round(avg(p.days_available), 1) AS rata_rata_hari,
       (array_agg(m.title ORDER BY p.days_available DESC, m.title))[1] AS contoh_film
  FROM availability_in_period('2019-01-01', '2019-04-01') p
  JOIN movies m USING (movie_id)
 GROUP BY p.relation
 ORDER BY jumlah_film DESC;

\echo '3. Film yang tersedia tanpa putus sepanjang 2017-2021'
SELECT m.title, m.release_year, t.valid_from, t.valid_to, t.relation
  FROM availability_throughout('2017-01-01', '2022-01-01') t
  JOIN movies m USING (movie_id)
 ORDER BY t.valid_from, m.title
 LIMIT 10;

\echo '4. Contoh pasangan film nyata untuk setiap relasi Allen (periode yang dimulai pada 2018)'
SELECT DISTINCT ON (allen_relation(a.valid_period, b.valid_period))
       allen_relation(a.valid_period, b.valid_period) AS relation,
       ma.title AS film_a, a.valid_period AS period_a,
       mb.title AS film_b, b.valid_period AS period_b
  FROM availability_history a
  JOIN availability_history b ON b.movie_id <> a.movie_id
  JOIN movies ma ON ma.movie_id = a.movie_id
  JOIN movies mb ON mb.movie_id = b.movie_id
 WHERE a.valid_from >= '2018-01-01' AND a.valid_from < '2019-01-01'
   AND b.valid_from >= '2018-01-01' AND b.valid_from < '2019-01-01'
 ORDER BY allen_relation(a.valid_period, b.valid_period),
          upper(a.valid_period) - lower(a.valid_period) DESC, ma.title, mb.title;

\echo '5. Film dan sekuelnya yang pernah tersedia bersamaan: relasi Allen antarperiode tayang'
WITH sequels AS (
    SELECT DISTINCT a.movie_id AS original_id, ma.title AS original,
                    b.movie_id AS sequel_id, mb.title AS sequel
      FROM availability_history a
      JOIN movies ma ON ma.movie_id = a.movie_id
      JOIN movies mb ON mb.title = ma.title || ' 2'
      JOIN availability_history b ON b.movie_id = mb.movie_id
), relations AS (
    SELECT s.original, s.sequel, r.relation, r.period_a * r.period_b AS together
      FROM sequels s
      CROSS JOIN LATERAL availability_relations(s.original_id, s.sequel_id) r
)
SELECT original, sequel,
       count(*)                                         AS pasangan_periode,
       string_agg(DISTINCT relation, ', ' ORDER BY relation) AS relasi,
       coalesce(sum(upper(together) - lower(together))
                FILTER (WHERE NOT isempty(together) AND isfinite(upper(together))), 0) AS hari_bersamaan
  FROM relations
 GROUP BY original, sequel
HAVING bool_or(relation NOT IN ('before', 'after', 'meets', 'met_by'))
 ORDER BY hari_bersamaan DESC, original
 LIMIT 10;
