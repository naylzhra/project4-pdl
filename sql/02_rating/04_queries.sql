-- Contoh query rating_history. Jalankan setelah 02_load.sql dan 03_operations.sql.
-- Interval [valid_from, valid_to): valid_to eksklusif, 'infinity' = rating terkini.

\echo '1. Rating sebuah film pada tanggal tertentu (timeslice)'
SELECT m.title, h.rating, h.valid_from, h.valid_to
  FROM rating_history h
  JOIN movies m USING (movie_id)
 WHERE m.title = 'Sew Torn'
   AND h.valid_period @> DATE '2025-06-15';

\echo '2. Top 10 rating sepanjang 2025 (rata-rata tertimbang durasi)'
-- Periode dipotong ke tahun 2025; bobotnya jumlah hari rating itu berlaku.
-- Hanya film yang rating-nya diketahui selama 365 hari penuh.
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

\echo '3. Perubahan rating terbesar dari 2018 ke 2026'
-- Dua timeslice digabung; hanya film yang punya rating pada kedua tanggal.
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

\echo '4. Film yang paling lama bertahan di rating >= 8 (COALESCE)'
-- rating_at_least menggabungkan periode bersambung, mis. 8.0 lalu 8.1.
-- Dimulai Juli 2022 karena sebelumnya ada periode tanpa data.
-- Banyak film bertahan selama seluruh rentang; yang seri diurutkan menurut
-- jumlah baris rating_history yang digabung menjadi satu periode.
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

\echo '5. Rata-rata rating semua film per tahun (timeslice tiap 15 Desember)'
-- Jumlah film berbeda tiap tahun, jadi rata-rata ini bukan tren film yang sama.
SELECT t::date                  AS tanggal,
       count(*)                 AS jumlah_film,
       round(avg(h.rating), 2)  AS rata_rata
  FROM generate_series(DATE '2022-12-15', DATE '2026-12-15', INTERVAL '1 year') t
  JOIN rating_history h ON h.valid_period @> t::date
 GROUP BY t
 ORDER BY t;
