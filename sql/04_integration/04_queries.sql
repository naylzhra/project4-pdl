\echo '1. Film rank 1 dengan rating lebih rendah daripada film Top 10 lain'
WITH coverage AS (
    SELECT *
    FROM integration_temporal_join(
        '2024-01-01', '2026-12-25', 1, 10
    )
), comparisons AS (
    SELECT winner.movie_id,
        winner.rating AS winner_rating,
        other.movie_id AS other_movie_id,
        other.rating AS other_rating,
        daterange(winner.valid_from, winner.valid_to, '[)')
            * daterange(other.valid_from, other.valid_to, '[)') AS period
    FROM coverage winner
    JOIN coverage other
    ON other.movie_id <> winner.movie_id
    AND other.valid_from < winner.valid_to
    AND winner.valid_from < other.valid_to
    WHERE winner.rank = 1
    AND other.rank <= 10
    AND other.rating > winner.rating
)
SELECT m.title AS number_one_film,
       c.winner_rating,
       other.title AS higher_rated_top10_film,
       c.other_rating,
       sum(upper(c.period) - lower(c.period)) AS overlap_days
FROM comparisons c
JOIN movies m ON m.movie_id = c.movie_id
JOIN movies other ON other.movie_id = c.other_movie_id
GROUP BY c.movie_id, m.title, c.winner_rating,
        c.other_movie_id, other.title, c.other_rating
ORDER BY overlap_days DESC, c.other_rating - c.winner_rating DESC,
        m.title, other.title
LIMIT 20;

\echo '2. Film kembali masuk Top 10 setelah jeda tersedia dengan rating >= 7'
WITH requested AS (
    SELECT vt_period('2024-01-01', '2026-12-25') AS period
), top10 AS (
    SELECT movie_id,
           valid_from,
           valid_to,
           lead(valid_from) OVER (
               PARTITION BY movie_id ORDER BY valid_from, valid_to
           ) AS next_from,
           lead(valid_to) OVER (
               PARTITION BY movie_id ORDER BY valid_from, valid_to
           ) AS next_to
    FROM popularity_history
), gaps AS (
    SELECT t.movie_id,
           daterange(t.valid_to, t.next_from, '[)') * w.period AS gap_period,
           t.next_from,
           t.next_to
    FROM top10 t
    CROSS JOIN requested w
    WHERE t.next_from IS NOT NULL
    AND t.next_from > t.valid_to
    AND t.next_from < upper(w.period)
), qualified AS (
    SELECT g.movie_id,
        g.gap_period,
        g.next_from,
        g.next_to,
        range_agg(
            a.valid_period * r.valid_period * g.gap_period
        ) AS coverage
    FROM gaps g
    JOIN availability_history a ON a.movie_id = g.movie_id
    JOIN rating_history r ON r.movie_id = g.movie_id
    WHERE r.rating >= 7
    AND a.valid_period && r.valid_period
    AND a.valid_period && g.gap_period
    AND r.valid_period && g.gap_period
    GROUP BY g.movie_id, g.gap_period, g.next_from, g.next_to
)
SELECT m.title,
    lower(q.gap_period) AS gap_from,
    upper(q.gap_period) AS gap_to,
    upper(q.gap_period) - lower(q.gap_period) AS gap_days,
    q.next_from AS reentry_from,
    q.next_to AS reentry_to
FROM qualified q
JOIN movies m ON m.movie_id = q.movie_id
WHERE q.gap_period <@ q.coverage
ORDER BY gap_days DESC, q.next_from, m.title
LIMIT 20;

\echo '3. Lonjakan peringkat terbesar pada dua periode Top 10 berurutan'
WITH requested AS (
    SELECT vt_period('2024-01-01', '2026-12-25') AS period
), ordered AS (
    SELECT movie_id,
        rank,
        valid_from,
        valid_to,
        lag(rank) OVER (
            PARTITION BY movie_id ORDER BY valid_from, valid_to
        ) AS previous_rank,
        lag(valid_from) OVER (
            PARTITION BY movie_id ORDER BY valid_from, valid_to
        ) AS previous_from,
        lag(valid_to) OVER (
            PARTITION BY movie_id ORDER BY valid_from, valid_to
        ) AS previous_to
      FROM popularity_history
), pairs AS (
    SELECT o.movie_id,
        o.previous_rank,
        o.rank AS current_rank,
        o.previous_rank - o.rank AS rank_jump,
        o.previous_from,
        o.previous_to,
        o.valid_from AS current_from,
        o.valid_to AS current_to
    FROM ordered o
    CROSS JOIN requested w
    WHERE o.previous_rank IS NOT NULL
    AND o.previous_rank > o.rank
    AND o.previous_to = o.valid_from
    AND o.previous_from >= lower(w.period)
    AND o.valid_to <= upper(w.period)
), qualified AS (
    SELECT p.*,
           r.rating
    FROM pairs p
    JOIN availability_history a ON a.movie_id = p.movie_id
    JOIN rating_history r ON r.movie_id = p.movie_id
    WHERE a.valid_period @> p.previous_from
    AND a.valid_period @> p.current_to - 1
    AND r.valid_period @> p.previous_from
    AND r.valid_period @> p.current_to - 1
)
SELECT m.title,
    q.previous_rank,
    q.current_rank,
    q.rank_jump,
    q.rating,
    q.previous_from,
    q.current_from,
    q.current_to
FROM qualified q
JOIN movies m ON m.movie_id = q.movie_id
ORDER BY q.rank_jump DESC, q.previous_from, m.title
LIMIT 20;

\echo '4. Genre dominan Netflix Top 10 pada setiap kuartal'
WITH quarters AS (
    SELECT q::date AS quarter_from,
           least(
               (q::date + INTERVAL '3 months')::date,
               DATE '2026-12-25'
           ) AS quarter_to
    FROM generate_series(
        DATE '2024-01-01',
        DATE '2026-10-01',
        INTERVAL '3 months'
    ) AS q
), popular AS (
    SELECT q.quarter_from,
        q.quarter_to,
        g.genre,
        p.movie_id,
        p.valid_period * daterange(q.quarter_from, q.quarter_to, '[)') AS period
    FROM quarters q
    JOIN popularity_history p
    ON p.valid_period && daterange(q.quarter_from, q.quarter_to, '[)')
    JOIN movie_genres g ON g.movie_id = p.movie_id
), rated_available AS (
    SELECT q.quarter_from,
        q.quarter_to,
        g.genre,
        a.movie_id,
        r.rating,
        a.valid_period * r.valid_period
            * daterange(q.quarter_from, q.quarter_to, '[)') AS period
    FROM quarters q
    JOIN availability_history a
    ON a.valid_period && daterange(q.quarter_from, q.quarter_to, '[)')
    JOIN rating_history r ON r.movie_id = a.movie_id
    AND r.valid_period && daterange(q.quarter_from, q.quarter_to, '[)')
    AND a.valid_period && r.valid_period
    JOIN movie_genres g ON g.movie_id = a.movie_id
), popularity_stats AS (
    SELECT quarter_from,
        quarter_to,
        genre,
        sum(upper(period) - lower(period)) AS popularity_days,
        count(DISTINCT movie_id) AS top10_films
    FROM popular
    GROUP BY quarter_from, quarter_to, genre
), rating_stats AS (
    SELECT quarter_from,
        quarter_to,
        genre,
        round(
            sum(rating * (upper(period) - lower(period)))
            / sum(upper(period) - lower(period)), 2
        ) AS average_rating
    FROM rated_available
    GROUP BY quarter_from, quarter_to, genre
), ranked AS (
    SELECT p.*,
        r.average_rating,
        row_number() OVER (
            PARTITION BY p.quarter_from
            ORDER BY p.popularity_days DESC,
                    r.average_rating DESC,
                    p.genre
        ) AS genre_rank
    FROM popularity_stats p
    JOIN rating_stats r
    ON r.quarter_from = p.quarter_from
    AND r.quarter_to = p.quarter_to
    AND r.genre = p.genre
)
SELECT quarter_from,
    quarter_to,
    genre,
    popularity_days,
    top10_films,
    average_rating
FROM ranked
WHERE genre_rank = 1
ORDER BY quarter_from;

\echo '5. Genre rating tertinggi dengan proporsi waktu Top 10 terendah'
WITH requested AS (
    SELECT vt_period('2024-01-01', '2026-12-25') AS period
), available AS (
    SELECT g.genre,
        a.movie_id,
        a.valid_period * w.period AS period
    FROM availability_history a
    JOIN movie_genres g ON g.movie_id = a.movie_id
    CROSS JOIN requested w
    WHERE a.valid_period && w.period
), rated_available AS (
    SELECT g.genre,
        a.movie_id,
        r.rating,
        a.valid_period * r.valid_period * w.period AS period
    FROM availability_history a
    JOIN rating_history r ON r.movie_id = a.movie_id
    JOIN movie_genres g ON g.movie_id = a.movie_id
    CROSS JOIN requested w
    WHERE a.valid_period && w.period
    AND a.valid_period && r.valid_period
    AND r.valid_period && w.period
), top10_available AS (
    SELECT g.genre,
        a.movie_id,
        a.valid_period * p.valid_period * w.period AS period
    FROM availability_history a
    JOIN popularity_history p ON p.movie_id = a.movie_id
    JOIN movie_genres g ON g.movie_id = a.movie_id
    CROSS JOIN requested w
    WHERE a.valid_period && w.period
    AND a.valid_period && p.valid_period
    AND p.valid_period && w.period
), available_stats AS (
    SELECT genre,
           sum(upper(period) - lower(period)) AS available_days,
           count(DISTINCT movie_id) AS films
    FROM available
    GROUP BY genre
), rating_stats AS (
    SELECT genre,
           round(
               sum(rating * (upper(period) - lower(period)))
               / sum(upper(period) - lower(period)), 2
           ) AS average_rating
    FROM rated_available
    GROUP BY genre
), top10_stats AS (
    SELECT genre,
           sum(upper(period) - lower(period)) AS top10_days
    FROM top10_available
    GROUP BY genre
)
SELECT a.genre,
    r.average_rating,
    round(
        coalesce(t.top10_days, 0)::numeric * 100 / a.available_days,
        2
    ) AS top10_proportion_pct,
    a.available_days,
    coalesce(t.top10_days, 0) AS top10_days,
    a.films
FROM available_stats a
JOIN rating_stats r USING (genre)
LEFT JOIN top10_stats t USING (genre)
WHERE a.available_days >= 30
AND a.films >= 2
ORDER BY r.average_rating DESC,
    top10_proportion_pct ASC,
    a.available_days DESC,
    a.genre
LIMIT 10;

\echo '6. Film dengan bukti lengkap availability, rating, dan Top 10'
WITH complete_coverage AS (
    SELECT movie_id,
           valid_from,
           valid_to,
           valid_to - valid_from AS coverage_days
    FROM integration_temporal_union(
        '2024-01-01', '2026-12-25'
    )
    WHERE sources @> ARRAY['availability', 'rating', 'popularity']
)
SELECT m.title,
       count(*) AS complete_periods,
       sum(c.coverage_days) AS complete_days,
       min(c.valid_from) AS first_complete_from,
       max(c.valid_to) AS last_complete_to
FROM complete_coverage c
JOIN movies m ON m.movie_id = c.movie_id
GROUP BY c.movie_id, m.title
ORDER BY complete_days DESC, complete_periods DESC, m.title
LIMIT 20;

\echo '7. Film tersedia di luar periode berating >= 7 dan masuk Top 10'
WITH not_qualified AS (
    SELECT movie_id,
           valid_from,
           valid_to,
           valid_to - valid_from AS available_days
    FROM integration_set_difference(
        '2024-01-01', '2026-12-25', 7, 10
    )
)
SELECT m.title,
       count(*) AS available_periods,
       sum(n.available_days) AS available_without_qualification_days,
       min(n.valid_from) AS first_period,
       max(n.valid_to) AS last_period
FROM not_qualified n
JOIN movies m ON m.movie_id = n.movie_id
GROUP BY n.movie_id, m.title
ORDER BY available_without_qualification_days DESC, m.title
LIMIT 20;
