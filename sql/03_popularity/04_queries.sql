-- Real-data demo; requires make load-popularity.
-- Q1: Top 10 membership at an arbitrary date (timeslice).
SELECT m.title, s.rank
FROM popularity_timeslice('2025-01-15') s
JOIN movies m USING (movie_id)
ORDER BY s.rank;

-- Q2: Selection of top-three tuples in January 2025, clipped to the window.
SELECT m.title, s.rank, s.valid_from, s.valid_to
FROM popularity_selection('2025-01-01', '2025-02-01', 3) s
JOIN movies m USING (movie_id)
ORDER BY s.valid_from, s.rank;

-- Q3: Projection (movie, valid time) in January; rank changes no longer
-- split consecutive membership. Missing/non-qualifying weeks stay gaps.
SELECT m.title, p.valid_from, p.valid_to
FROM popularity_projection('2025-01-01', '2025-02-01') p
JOIN movies m USING (movie_id)
ORDER BY m.title, p.valid_from;

-- Q4: Top movies over a month, sorted by days at #1, then total days in
-- Top 10, then average rank. Dates represent weekly observation coverage.
SELECT m.title, p.best_rank, p.days_at_number_one, p.days_in_top10, p.average_rank
FROM popularity_top_period('2025-01-01', '2025-02-01') p
JOIN movies m USING (movie_id)
ORDER BY p.days_at_number_one DESC, p.days_in_top10 DESC, p.average_rank, m.title
LIMIT 10;

-- Q5: Trajectory of the film at rank 1 on the reference date.
WITH winner AS (
    SELECT movie_id FROM popularity_timeslice('2025-01-15') WHERE rank = 1
)
SELECT m.title, h.rank, h.valid_from, h.valid_to
FROM popularity_history h JOIN movies m USING (movie_id)
JOIN winner w ON w.movie_id = h.movie_id
ORDER BY h.valid_from;
