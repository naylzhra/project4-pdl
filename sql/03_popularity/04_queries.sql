-- Q1: Film apa saja yang berada dalam Top 10 pada 15 Januari 2025? (timeslice)
SELECT m.title, s.rank
FROM popularity_timeslice('2025-01-15') s
JOIN movies m USING (movie_id)
ORDER BY s.rank;

-- Q2: Film apa saja yang menempati tiga peringkat teratas selama Januari 2025? (temporal selection)
SELECT m.title, s.rank, s.valid_from, s.valid_to
FROM popularity_selection('2025-01-01', '2025-02-01', 3) s
JOIN movies m USING (movie_id)
ORDER BY s.valid_from, s.rank;

-- Q3: Pada periode kapan saja suatu film berada dalam Top 10 selama Januari 2025? (projection)
SELECT m.title, p.valid_from, p.valid_to
FROM popularity_projection('2025-01-01', '2025-02-01') p
JOIN movies m USING (movie_id)
ORDER BY m.title, p.valid_from;

-- Q4: Film apa yang paling populer selama Januari 2025? 
SELECT m.title, p.best_rank, p.days_at_number_one, p.days_in_top10, p.average_rank
FROM popularity_top_period('2025-01-01', '2025-02-01') p
JOIN movies m USING (movie_id)
ORDER BY p.days_at_number_one DESC, p.days_in_top10 DESC, p.average_rank, m.title
LIMIT 10;

-- Q5: Bagaimana riwayat popularitas film yang menempati peringkat pertama pada 15 Januari 2025? (timeslice dengan pencarian riwayat temporal)
WITH winner AS (
    SELECT movie_id FROM popularity_timeslice('2025-01-15') WHERE rank = 1
)
SELECT m.title, h.rank, h.valid_from, h.valid_to
FROM popularity_history h JOIN movies m USING (movie_id)
JOIN winner w ON w.movie_id = h.movie_id
ORDER BY h.valid_from;
