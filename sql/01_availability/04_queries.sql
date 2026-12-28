\echo '1. Film yang tersedia pada 15 Juni 2025 (timeslice)'
SELECT count(*) AS jumlah_film FROM availability_on('2025-06-15');

SELECT m.title, m.release_year, a.valid_from, a.valid_to
  FROM availability_on('2025-06-15') a
  JOIN movies m USING (movie_id)
 ORDER BY a.valid_from, m.title
 LIMIT 10;

\echo '2. Film yang tersedia pada periode Desember 2025, dikelompokkan menurut relasi Allen terhadap periode itu'
SELECT relation,
       count(*)                    AS jumlah_film,
       round(avg(days_available), 1) AS rata_rata_hari
  FROM availability_in_period('2025-12-01', '2026-01-01')
 GROUP BY relation
 ORDER BY jumlah_film DESC;

\echo '3. Film yang tersedia sepanjang Desember 2025 dan dihapus tidak lama setelahnya'
SELECT m.title, t.valid_from, t.valid_to, t.relation
  FROM availability_throughout('2025-12-01', '2026-01-01') t
  JOIN movies m USING (movie_id)
 WHERE t.valid_to < '2026-02-01'
 ORDER BY t.valid_to, m.title
 LIMIT 10;

\echo '4. Film yang ditambahkan dan dihapus di dalam tahun 2025 (during), periode tersingkat'
SELECT m.title, p.valid_from, p.valid_to, p.days_available
  FROM availability_in_period('2025-01-01', '2026-01-01') p
  JOIN movies m USING (movie_id)
 WHERE p.relation = 'during'
 ORDER BY p.days_available, m.title
 LIMIT 10;

\echo '5. Contoh pasangan film nyata untuk setiap relasi Allen (periode yang dimulai pada 2025)'
WITH pairs AS (
    SELECT allen_relation(a.valid_period, b.valid_period) AS relation,
           a.movie_id AS movie_a, a.valid_period AS period_a,
           b.movie_id AS movie_b, b.valid_period AS period_b
      FROM availability_history a
      JOIN availability_history b ON b.movie_id <> a.movie_id
     WHERE a.valid_from >= '2025-01-01' AND a.valid_from < '2026-01-01'
       AND b.valid_from >= '2025-01-01' AND b.valid_from < '2026-01-01'
)
SELECT DISTINCT ON (p.relation)
       p.relation, ma.title AS film_a, p.period_a, mb.title AS film_b, p.period_b
  FROM pairs p
  JOIN movies ma ON ma.movie_id = p.movie_a
  JOIN movies mb ON mb.movie_id = p.movie_b
 ORDER BY p.relation, upper(p.period_a) - lower(p.period_a) DESC, ma.title, mb.title;

\echo '6. Jumlah pasangan periode untuk setiap relasi Allen (semua film)'
SELECT allen_relation(a.valid_period, b.valid_period) AS relation, count(*) AS jumlah_pasangan
  FROM availability_history a
  JOIN availability_history b ON b.movie_id < a.movie_id
 GROUP BY 1
 ORDER BY 2 DESC;

\echo '7. Film yang paling sering kembali tayang: relasi antarperiode film yang sama'
WITH returns AS (
    SELECT movie_id, count(*) AS jumlah_periode
      FROM availability_history
     GROUP BY movie_id
    HAVING count(*) > 1
)
SELECT m.title, r.jumlah_periode,
       string_agg(h.valid_period::text, ' ' ORDER BY h.valid_from) AS periode
  FROM returns r
  JOIN movies m USING (movie_id)
  JOIN availability_history h USING (movie_id)
 GROUP BY m.title, r.jumlah_periode
 ORDER BY r.jumlah_periode DESC, m.title
 LIMIT 5;

WITH top AS (
    SELECT h.movie_id
      FROM availability_history h
      JOIN movies m USING (movie_id)
     GROUP BY h.movie_id, m.title
     ORDER BY count(*) DESC, m.title
     LIMIT 1
)
SELECT m.title, r.period_a, r.period_b, r.relation, lower(r.period_b) - upper(r.period_a) AS jeda_hari
  FROM top t
  JOIN movies m USING (movie_id)
  CROSS JOIN LATERAL availability_relations(t.movie_id, t.movie_id) r
 WHERE lower(r.period_b) = (SELECT min(h.valid_from) FROM availability_history h
                             WHERE h.movie_id = t.movie_id AND h.valid_from > lower(r.period_a));
