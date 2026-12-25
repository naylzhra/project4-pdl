-- Primary integration demo. The first query combines temporal JOIN,
-- UNION and SET DIFFERENCE for a complete cross-table analysis.

\echo '1. Complex cross-table analysis (JOIN + UNION + SET DIFFERENCE)'
WITH coverage AS (
    SELECT movie_id,
          count(*) AS qualifying_periods,
          sum(valid_to - valid_from) AS qualifying_days,
          min(rating) AS min_rating,
          max(rating) AS max_rating,
          min(rank) AS best_rank,
          max(rank) AS worst_rank
     FROM integration_temporal_join(
          '2025-01-01', '2026-01-01', 7.5, 3
     )
     GROUP BY movie_id
), union_sources AS (
     SELECT u.movie_id,
          array_agg(DISTINCT s.source ORDER BY s.source) AS sources
     FROM integration_temporal_union('2025-01-01', '2026-01-01') u
     CROSS JOIN LATERAL unnest(u.sources) AS s(source)
     GROUP BY u.movie_id
), not_qualified AS (
     SELECT movie_id,
          sum(valid_to - valid_from) AS available_without_qualification_days
     FROM integration_set_difference('2025-01-01', '2026-01-01', 7.5, 3)
     GROUP BY movie_id
)
SELECT m.title,
     c.qualifying_periods,
     c.qualifying_days,
     c.min_rating,
     c.max_rating,
     c.best_rank,
     c.worst_rank,
     u.sources,
     coalesce(n.available_without_qualification_days, 0)
          AS available_without_qualification_days
FROM coverage c
JOIN movies m USING (movie_id)
LEFT JOIN union_sources u USING (movie_id)
LEFT JOIN not_qualified n USING (movie_id)
ORDER BY c.qualifying_days DESC, c.best_rank, m.title
LIMIT 20;

\echo '2. Temporal UNION of all three histories'
SELECT m.title, u.valid_from, u.valid_to, u.sources
FROM integration_temporal_union('2025-01-01', '2026-01-01') u
JOIN movies m USING (movie_id)
ORDER BY u.valid_from, m.title
LIMIT 20;

\echo '3. Availability minus rating/popularity qualification'
SELECT m.title,
     d.valid_from,
     d.valid_to,
     d.valid_to - d.valid_from AS days
FROM integration_set_difference('2025-01-01', '2026-01-01', 7.5, 3) d
JOIN movies m USING (movie_id)
ORDER BY days DESC, m.title
LIMIT 20;
