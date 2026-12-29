-- Q1: Berapa rating film Barbie pada 15 September 2025? (timeslice)
SELECT m.title, h.rating, h.valid_from, h.valid_to
  FROM rating_history h
  JOIN movies m USING (movie_id)
 WHERE m.title = 'Barbie'
   AND h.valid_period @> DATE '2025-09-15';

-- Q2: Apa saja 10 film dengan rata-rata rating tertinggi sepanjang 2025? (rata-rata tertimbang durasi)
WITH potongan AS (
    SELECT movie_id, rating,
           valid_period * daterange('2025-01-01', '2026-01-01') AS p
      FROM rating_history
     WHERE valid_period && daterange('2025-01-01', '2026-01-01')
)
SELECT m.title,
       round(sum(rating * (upper(p) - lower(p))) / sum(upper(p) - lower(p)), 2) AS rata_rata
  FROM potongan
  JOIN movies m USING (movie_id)
 GROUP BY m.movie_id, m.title
HAVING sum(upper(p) - lower(p)) = 365
 ORDER BY rata_rata DESC, m.title
 LIMIT 10;

-- Q3: Film apa yang ratingnya paling banyak berubah dari 2018 ke 2026? (join dua timeslice)
SELECT m.title,
       awal.rating                 AS rating_2018,
       akhir.rating                AS rating_2026,
       akhir.rating - awal.rating  AS selisih
  FROM rating_history awal
  JOIN rating_history akhir USING (movie_id)
  JOIN movies m USING (movie_id)
 WHERE awal.valid_period  @> DATE '2018-05-01'
   AND akhir.valid_period @> DATE '2026-12-24'
 ORDER BY abs(akhir.rating - awal.rating) DESC, m.title
 LIMIT 10;

-- Q4: Film apa yang paling lama bertahan pada rating minimal 8 sejak Juli 2022? (coalesce)
SELECT m.title, r.valid_from, r.valid_to,
       r.valid_to - r.valid_from AS lama_hari,
       (SELECT count(*)
          FROM rating_history h
         WHERE h.movie_id = r.movie_id
           AND h.valid_period && daterange(r.valid_from, r.valid_to)) AS baris_digabung
  FROM rating_at_least(8, '2022-07-01', '2026-12-25') r
  JOIN movies m USING (movie_id)
 ORDER BY lama_hari DESC, baris_digabung DESC, m.title
 LIMIT 10;

-- Q5: Berapa rata-rata rating semua film pada 15 Desember setiap tahun? (timeslice)
SELECT t::date                  AS tanggal,
       count(*)                 AS jumlah_film,
       round(avg(h.rating), 2)  AS rata_rata
  FROM generate_series(DATE '2022-12-15', DATE '2026-12-15', INTERVAL '1 year') t
  JOIN rating_history h ON h.valid_period @> t::date
 GROUP BY t
 ORDER BY t;
