-- ============================================================
-- GROUP 12 — LAB 4 QUERIES
-- OLTP: group_12_oltp schema (title_display / person_display)
-- OLAP: group_12_olap schema (fact_title / dim_* / bridge_*)
-- ============================================================

SET search_path TO group_12_oltp, public;

-- ============================================================
-- OLTP Q1: The Shawshank Redemption detail page
-- ============================================================
-- Uses title_display PK lookup — single row, index-only scan.
-- top_cast is stored as JSONB; we slice to the top 5 by ordering.
SELECT
    td.primary_title,
    td.start_year,
    td.runtime_minutes,
    td.average_rating,
    td.num_votes,
    array_to_string(td.genres, ', ')                          AS genres,
    (
        SELECT string_agg(elem->>'name', ', ' ORDER BY (elem->>'ordering')::int)
        FROM (
            SELECT elem
            FROM jsonb_array_elements(td.top_cast) AS elem
            ORDER BY (elem->>'ordering')::int
            LIMIT 5
        ) top5
    )                                                          AS top_cast,
    array_to_string(td.directors, ', ')                       AS director
FROM group_12_oltp.title_display td
WHERE td.primary_title = 'The Shawshank Redemption'
  AND td.title_type    = 'movie'
;

-- ============================================================
-- OLTP Q2: Search — Game of Thrones
-- ============================================================
-- Trigram index on title_display handles the LIKE.
-- CASE trick sorts exact match first, then by votes DESC.
SELECT
    td.tconst,
    td.primary_title,
    td.title_type,
    td.start_year,
    td.average_rating,
    td.num_votes
FROM group_12_oltp.title_display td
WHERE td.primary_title ILIKE '%Game of Thrones%'
ORDER BY
    CASE WHEN td.primary_title = 'Game of Thrones' THEN 0 ELSE 1 END,
    td.num_votes DESC NULLS LAST
;

-- ============================================================
-- OLTP Q3: Person page — Leonardo DiCaprio
-- ============================================================
-- person_display PK lookup; filmography is pre-built JSONB.
-- We unnest it to return one row per title.
SELECT
    elem->>'tconst'  AS tconst,
    elem->>'title'   AS primary_title,
    (elem->>'year')::int AS start_year,
    elem->>'role'    AS category,
    (elem->>'rating')::numeric AS average_rating
FROM group_12_oltp.person_display pd,
     jsonb_array_elements(pd.filmography) AS elem
WHERE pd.nconst = 'nm0000138'
ORDER BY
    (elem->>'year')::int DESC NULLS LAST,
    elem->>'title' ASC
;

-- ============================================================
-- OLTP Q4: Top 20 movies of 2023
-- ============================================================
-- Covered by idx_title_display_type_year_votes_rating.
SELECT
    td.tconst,
    td.primary_title,
    td.average_rating,
    td.num_votes,
    array_to_string(td.genres, ', ') AS genres
FROM group_12_oltp.title_display td
WHERE td.title_type  = 'movie'
  AND td.start_year  = 2023
  AND td.num_votes  >= 10000
ORDER BY
    td.average_rating DESC,
    td.num_votes DESC
LIMIT 20
;

-- ============================================================
-- OLTP Q5: Cast & crew of Inception (tt1375666)
-- ============================================================
-- Joins title_cast + title_crew for the full picture,
-- unioned and sorted by ordering.
SELECT
    p.primary_name  AS person_name,
    tc.category,
    tc.job,
    tc.characters,
    tc.ordering
FROM group_12_oltp.title_cast tc
JOIN group_12_oltp.people p ON p.nconst = tc.person_id
WHERE tc.title_id = 'tt1375666'

UNION ALL

SELECT
    p.primary_name  AS person_name,
    cr.role         AS category,
    NULL            AS job,
    NULL            AS characters,
    0               AS ordering
FROM group_12_oltp.title_crew cr
JOIN group_12_oltp.people p ON p.nconst = cr.person_id
WHERE cr.title_id = 'tt1375666'

ORDER BY ordering ASC
;

-- ============================================================
-- OLTP Q6: Breaking Bad episodes with ratings
-- ============================================================
-- idx_episodes_parent drives the lookup; joins to title_display
-- for episode title and ratings.
SELECT
    e.season_number,
    e.episode_number,
    td.primary_title   AS episode_title,
    r.average_rating,
    r.num_votes
FROM group_12_oltp.episodes e
JOIN group_12_oltp.titles t   ON t.tconst  = e.tconst
JOIN group_12_oltp.title_display td ON td.tconst = e.tconst
LEFT JOIN group_12_oltp.ratings r   ON r.tconst  = e.tconst
WHERE e.parent_tconst = 'tt0903747'
ORDER BY
    e.season_number  ASC,
    e.episode_number ASC
;

-- ============================================================
-- OLTP Q7: Autocomplete — titles starting with "The Dark"
-- ============================================================
-- idx_title_display_prefix (varchar_pattern_ops) handles LIKE 'X%'.
SELECT
    td.tconst,
    td.primary_title,
    td.title_type,
    td.start_year,
    td.num_votes
FROM group_12_oltp.title_display td
WHERE td.primary_title LIKE 'The Dark%'
ORDER BY td.num_votes DESC NULLS LAST
LIMIT 10
;

-- ============================================================
-- OLTP Q8: Recent Horror movies with a rating
-- ============================================================
-- GIN index on genres array + partial rating index.
SELECT
    td.tconst,
    td.primary_title,
    td.start_year,
    td.average_rating,
    td.num_votes
FROM group_12_oltp.title_display td
WHERE td.title_type      = 'movie'
  AND 'Horror'           = ANY(td.genres)
  AND td.average_rating IS NOT NULL
ORDER BY
    td.start_year      DESC,
    td.average_rating  DESC
LIMIT 10
;

-- ============================================================
-- OLTP Q9: Director page — Christopher Nolan (nm0634240)
-- ============================================================
-- person_display PK lookup; filter filmography to director role.
SELECT
    elem->>'tconst'          AS tconst,
    elem->>'title'           AS primary_title,
    (elem->>'year')::int     AS start_year,
    (elem->>'rating')::numeric AS average_rating,
    (elem->>'num_votes')::int  AS num_votes,
    td.genres
FROM group_12_oltp.person_display pd,
     jsonb_array_elements(pd.filmography) AS elem
JOIN group_12_oltp.title_display td
  ON td.tconst = elem->>'tconst'
WHERE pd.nconst    = 'nm0634240'
  AND elem->>'role' = 'director'
ORDER BY (elem->>'year')::int DESC NULLS LAST
;

-- ============================================================
-- OLTP Q10: "More Like This" — Inception (tt1375666)
-- ============================================================
-- Find Inception's rating and genres, then match other movies.
WITH inception AS (
    SELECT
        td.average_rating,
        td.genres
    FROM group_12_oltp.title_display td
    WHERE td.tconst = 'tt1375666'
),
shared AS (
    SELECT
        td.tconst,
        td.primary_title,
        td.average_rating,
        (
            SELECT COUNT(*)
            FROM unnest(td.genres) g(genre)
            WHERE g.genre = ANY((SELECT genres FROM inception))
        ) AS shared_genre_count
    FROM group_12_oltp.title_display td, inception i
    WHERE td.tconst      <> 'tt1375666'
      AND td.title_type   = 'movie'
      AND td.num_votes   >= 10000
      AND td.average_rating BETWEEN i.average_rating - 1.0
                                AND i.average_rating + 1.0
      AND td.genres && (SELECT genres FROM inception)
)
SELECT
    tconst,
    primary_title,
    average_rating,
    shared_genre_count
FROM shared
WHERE shared_genre_count > 0
ORDER BY
    shared_genre_count DESC,
    average_rating     DESC
LIMIT 5
;


-- ============================================================
-- OLAP QUERIES
-- ============================================================

SET search_path TO group_12_olap, public;

-- ============================================================
-- OLAP Q1: Top genres by decade (1920s–2020s)
-- ============================================================
WITH genre_decade_counts AS (
    SELECT
        dt.decade,
        dg.genre_name      AS genre,
        COUNT(*)           AS title_count
    FROM group_12_olap.fact_title ft
    JOIN group_12_olap.dim_time dt
      ON dt.time_key = ft.time_key
    JOIN group_12_olap.bridge_title_genre btg
      ON btg.title_key = ft.title_key
    JOIN group_12_olap.dim_genre dg
      ON dg.genre_key = btg.genre_key
    WHERE dt.decade BETWEEN 1920 AND 2020
    GROUP BY dt.decade, dg.genre_name
),
ranked AS (
    SELECT
        decade,
        genre,
        title_count,
        RANK() OVER (PARTITION BY decade ORDER BY title_count DESC) AS rank
    FROM genre_decade_counts
)
SELECT decade, genre, title_count, rank
FROM ranked
WHERE rank <= 3
ORDER BY decade, rank
;

-- ============================================================
-- OLAP Q2: Actors in highly rated titles (rating >= 8.0)
-- ============================================================
SELECT
    dp.nconst,
    dp.primary_name        AS person_name,
    COUNT(DISTINCT ft.title_key) AS high_rated_count
FROM group_12_olap.bridge_title_person btp
JOIN group_12_olap.dim_person dp
  ON dp.person_key = btp.person_key
JOIN group_12_olap.fact_title ft
  ON ft.title_key = btp.title_key
WHERE btp.role_category IN ('actor', 'actress')
  AND ft.average_rating  >= 8.0
GROUP BY dp.nconst, dp.primary_name
ORDER BY high_rated_count DESC
LIMIT 10
;

-- ============================================================
-- OLAP Q3: Average runtime per decade (movies only)
-- ============================================================
SELECT
    dt.decade,
    ROUND(AVG(ft.runtime_minutes), 1) AS avg_runtime,
    COUNT(*)                           AS movie_count
FROM group_12_olap.fact_title ft
JOIN group_12_olap.dim_time dt
  ON dt.time_key = ft.time_key
JOIN group_12_olap.dim_title_type dtt
  ON dtt.title_type_key = ft.title_type_key
WHERE dtt.title_type       = 'movie'
  AND ft.runtime_minutes BETWEEN 30 AND 300
  AND dt.decade BETWEEN 1920 AND 2020
GROUP BY dt.decade
ORDER BY dt.decade
;

-- ============================================================
-- OLAP Q4: Directors getting better or worse?
-- ============================================================
WITH director_movies AS (
    SELECT
        dp.nconst,
        dp.primary_name                                        AS director_name,
        ft.average_rating,
        ft.num_votes,
        dt.year,
        ROW_NUMBER() OVER (
            PARTITION BY dp.nconst
            ORDER BY dt.year, ft.tconst
        )                                                      AS movie_rank,
        COUNT(*) OVER (PARTITION BY dp.nconst)                AS total_movies
    FROM group_12_olap.bridge_title_person btp
    JOIN group_12_olap.dim_person dp
      ON dp.person_key = btp.person_key
    JOIN group_12_olap.fact_title ft
      ON ft.title_key = btp.title_key
    JOIN group_12_olap.dim_time dt
      ON dt.time_key = ft.time_key
    JOIN group_12_olap.dim_title_type dtt
      ON dtt.title_type_key = ft.title_type_key
    WHERE btp.role_category  = 'director'
      AND dtt.title_type     = 'movie'
      AND ft.num_votes       >= 1000
      AND ft.average_rating IS NOT NULL
),
qualified AS (
    SELECT *
    FROM director_movies
    WHERE total_movies >= 5
),
halves AS (
    SELECT
        nconst,
        director_name,
        total_movies,
        AVG(average_rating) FILTER (
            WHERE movie_rank <= total_movies / 2
        )                                                      AS first_half_avg_rating,
        AVG(average_rating) FILTER (
            WHERE movie_rank > total_movies / 2
        )                                                      AS second_half_avg_rating
    FROM qualified
    GROUP BY nconst, director_name, total_movies
)
SELECT
    nconst,
    director_name,
    total_movies,
    ROUND(first_half_avg_rating::numeric, 3)  AS first_half_avg_rating,
    ROUND(second_half_avg_rating::numeric, 3) AS second_half_avg_rating,
    ROUND((second_half_avg_rating - first_half_avg_rating)::numeric, 3) AS improvement
FROM halves
WHERE first_half_avg_rating  IS NOT NULL
  AND second_half_avg_rating IS NOT NULL
ORDER BY improvement DESC
LIMIT 20
;

-- ============================================================
-- OLAP Q5: TV series vs movies trend (2000–2024)
-- ============================================================
SELECT
    dt.year,
    COUNT(*)                                                        AS total_titles,
    COUNT(*) FILTER (WHERE dtt.title_type = 'movie')                AS movie_count,
    ROUND(
        100.0 * COUNT(*) FILTER (WHERE dtt.title_type = 'movie')
        / NULLIF(COUNT(*), 0), 2
    )                                                               AS movie_pct,
    COUNT(*) FILTER (WHERE dtt.title_type = 'tvSeries')             AS series_count,
    ROUND(
        100.0 * COUNT(*) FILTER (WHERE dtt.title_type = 'tvSeries')
        / NULLIF(COUNT(*), 0), 2
    )                                                               AS series_pct
FROM group_12_olap.fact_title ft
JOIN group_12_olap.dim_time dt
  ON dt.time_key = ft.time_key
JOIN group_12_olap.dim_title_type dtt
  ON dtt.title_type_key = ft.title_type_key
WHERE dt.year BETWEEN 2000 AND 2024
GROUP BY dt.year
ORDER BY dt.year
;

-- ============================================================
-- OLAP Q6: One-hit wonders
-- ============================================================
WITH qualifying_titles AS (
    SELECT ft.title_key, ft.tconst, ft.average_rating, ft.num_votes
    FROM group_12_olap.fact_title ft
    WHERE ft.num_votes      > 100000
      AND ft.average_rating > 8.0
),
person_counts AS (
    SELECT
        btp.person_key,
        COUNT(DISTINCT btp.title_key) AS qualifying_count
    FROM group_12_olap.bridge_title_person btp
    JOIN qualifying_titles qt
      ON qt.title_key = btp.title_key
    GROUP BY btp.person_key
)
SELECT
    dp.nconst,
    dp.primary_name        AS person_name,
    qt.tconst,
    stb.primaryTitle       AS title_name,
    qt.average_rating,
    qt.num_votes
FROM person_counts pc
JOIN group_12_olap.dim_person dp
  ON dp.person_key = pc.person_key
JOIN group_12_olap.bridge_title_person btp
  ON btp.person_key = pc.person_key
JOIN qualifying_titles qt
  ON qt.title_key = btp.title_key
JOIN public.stg_title_basics stb
  ON stb.tconst = qt.tconst
WHERE pc.qualifying_count = 1
ORDER BY qt.num_votes DESC
;

-- ============================================================
-- OLAP Q7: Best genre combinations (movies, numVotes >= 1000)
-- ============================================================
SELECT
    stb.genres                             AS genre_combination,
    COUNT(*)                               AS title_count,
    ROUND(AVG(ft.average_rating)::numeric, 2) AS avg_rating
FROM group_12_olap.fact_title ft
JOIN group_12_olap.dim_title_type dtt
  ON dtt.title_type_key = ft.title_type_key
JOIN public.stg_title_basics stb
  ON stb.tconst = ft.tconst
WHERE dtt.title_type    = 'movie'
  AND ft.num_votes     >= 1000
  AND ft.average_rating IS NOT NULL
  AND stb.genres        IS NOT NULL
GROUP BY stb.genres
ORDER BY avg_rating DESC
LIMIT 20
;

-- ============================================================
-- OLAP Q8: Birth decade productivity (actors/directors, rating > 7.0)
-- ============================================================
-- NOTE: birth_decade is used as a demographic proxy only.
-- It does NOT represent nationality. A person born in the 1960s
-- could be from any country. Results should be interpreted with
-- this limitation in mind.
SELECT
    dp.birth_decade,
    COUNT(DISTINCT dp.person_key)             AS person_count,
    ROUND(AVG(ft.average_rating)::numeric, 2) AS avg_title_rating
FROM group_12_olap.bridge_title_person btp
JOIN group_12_olap.dim_person dp
  ON dp.person_key = btp.person_key
JOIN group_12_olap.fact_title ft
  ON ft.title_key = btp.title_key
WHERE btp.role_category IN ('actor', 'actress', 'director')
  AND ft.average_rating   > 7.0
  AND dp.birth_decade     IS NOT NULL
  AND dp.birth_decade BETWEEN 1920 AND 1990
GROUP BY dp.birth_decade
ORDER BY dp.birth_decade
;

-- ============================================================
-- OLAP Q9: Longest career gap for prolific directors
-- ============================================================
WITH director_years AS (
    SELECT
        dp.nconst,
        dp.primary_name                        AS director_name,
        dt.year,
        COUNT(*) OVER (PARTITION BY dp.nconst) AS total_movies
    FROM group_12_olap.bridge_title_person btp
    JOIN group_12_olap.dim_person dp
      ON dp.person_key = btp.person_key
    JOIN group_12_olap.fact_title ft
      ON ft.title_key = btp.title_key
    JOIN group_12_olap.dim_time dt
      ON dt.time_key = ft.time_key
    JOIN group_12_olap.dim_title_type dtt
      ON dtt.title_type_key = ft.title_type_key
    WHERE btp.role_category = 'director'
      AND dtt.title_type    = 'movie'
),
qualified AS (
    SELECT DISTINCT nconst, director_name, year, total_movies
    FROM director_years
    WHERE total_movies >= 10
),
with_next AS (
    SELECT
        nconst,
        director_name,
        total_movies,
        year                                                    AS gap_from_year,
        LEAD(year) OVER (PARTITION BY nconst ORDER BY year)    AS gap_to_year
    FROM qualified
)
SELECT
    nconst,
    director_name,
    total_movies,
    MAX(gap_to_year - gap_from_year) AS longest_gap_years,
    (ARRAY_AGG(gap_from_year ORDER BY (gap_to_year - gap_from_year) DESC))[1] AS gap_from_year,
    (ARRAY_AGG(gap_to_year   ORDER BY (gap_to_year - gap_from_year) DESC))[1] AS gap_to_year
FROM with_next
WHERE gap_to_year IS NOT NULL
GROUP BY nconst, director_name, total_movies
ORDER BY longest_gap_years DESC
LIMIT 15
;

-- ============================================================
-- OLAP Q10: Career score for actors
-- Formula: SUM(rating * ln(numVotes)) / SUM(ln(numVotes))
-- ============================================================
SELECT
    dp.nconst,
    dp.primary_name                                              AS actor_name,
    ROUND(
        (SUM(ft.average_rating * LN(ft.num_votes::numeric))
         / NULLIF(SUM(LN(ft.num_votes::numeric)), 0))::numeric
    , 4)                                                         AS career_score,
    COUNT(*)                                                     AS movie_count,
    ROUND(SUM(LN(ft.num_votes::numeric))::numeric, 2)           AS total_weighted_votes
FROM group_12_olap.bridge_title_person btp
JOIN group_12_olap.dim_person dp
  ON dp.person_key = btp.person_key
JOIN group_12_olap.fact_title ft
  ON ft.title_key = btp.title_key
JOIN group_12_olap.dim_title_type dtt
  ON dtt.title_type_key = ft.title_type_key
WHERE btp.role_category  IN ('actor', 'actress')
  AND dtt.title_type      = 'movie'
  AND ft.num_votes       >= 100
  AND ft.average_rating  IS NOT NULL
GROUP BY dp.nconst, dp.primary_name
HAVING COUNT(*) >= 5
ORDER BY career_score DESC
LIMIT 20;