-- ============================================================
-- GROUP 12 OLAP - OPTIMIZED LAB 4 VERSION
-- ============================================================

CREATE SCHEMA IF NOT EXISTS group_12_olap;
SET search_path TO group_12_olap, public;

-- ============================================================
-- CLEAN
-- ============================================================

DROP TABLE IF EXISTS bridge_title_person CASCADE;
DROP TABLE IF EXISTS bridge_title_genre CASCADE;
DROP TABLE IF EXISTS fact_title CASCADE;
DROP TABLE IF EXISTS dim_person CASCADE;
DROP TABLE IF EXISTS dim_genre CASCADE;
DROP TABLE IF EXISTS dim_time CASCADE;
DROP TABLE IF EXISTS dim_title_type CASCADE;

-- ============================================================
-- DIMENSIONS
-- ============================================================

CREATE TABLE dim_title_type (
    title_type_key SERIAL PRIMARY KEY,
    title_type VARCHAR(20) UNIQUE NOT NULL
);

CREATE TABLE dim_time (
    time_key SERIAL PRIMARY KEY,
    year INTEGER UNIQUE NOT NULL,
    decade INTEGER NOT NULL,
    century INTEGER NOT NULL,
    decade_label VARCHAR(10) NOT NULL
);

CREATE TABLE dim_genre (
    genre_key SERIAL PRIMARY KEY,
    genre_name VARCHAR(50) UNIQUE NOT NULL
);

CREATE TABLE dim_person (
    person_key SERIAL PRIMARY KEY,
    nconst VARCHAR(12) UNIQUE NOT NULL,
    primary_name TEXT,
    birth_year INTEGER,
    birth_decade INTEGER,
    death_year INTEGER,
    is_alive BOOLEAN,
    primary_profession TEXT
);

-- ============================================================
-- FACT TABLE
-- ============================================================

CREATE TABLE fact_title (
    title_key SERIAL PRIMARY KEY,
    tconst VARCHAR(12) UNIQUE NOT NULL,
    title_type_key INTEGER REFERENCES dim_title_type(title_type_key),
    time_key INTEGER REFERENCES dim_time(time_key),
    runtime_minutes INTEGER,
    average_rating NUMERIC(3,1),
    num_votes INTEGER,
    is_adult BOOLEAN,
    cast_count INTEGER,
    genre_count INTEGER
);

-- ============================================================
-- BRIDGE TABLES
-- ============================================================

CREATE TABLE bridge_title_genre (
    title_key INTEGER NOT NULL REFERENCES fact_title(title_key),
    genre_key INTEGER NOT NULL REFERENCES dim_genre(genre_key),
    PRIMARY KEY (title_key, genre_key)
);

CREATE TABLE bridge_title_person (
    title_key INTEGER NOT NULL REFERENCES fact_title(title_key),
    person_key INTEGER NOT NULL REFERENCES dim_person(person_key),
    role_category VARCHAR(50) NOT NULL,
    ordering INTEGER NOT NULL,
    PRIMARY KEY (title_key, person_key, role_category, ordering)
);

-- ============================================================
-- ETL - DIMENSIONS
-- ============================================================

-- Title types
INSERT INTO dim_title_type (title_type)
SELECT DISTINCT tb.titleType
FROM public.stg_title_basics tb
WHERE tb.titleType IS NOT NULL
ORDER BY tb.titleType;

-- Time
INSERT INTO dim_time (year, decade, century, decade_label)
SELECT DISTINCT
    tb.startYear AS year,
    (tb.startYear / 10) * 10 AS decade,
    ((tb.startYear - 1) / 100) + 1 AS century,
    ((tb.startYear / 10) * 10)::TEXT || 's' AS decade_label
FROM public.stg_title_basics tb
WHERE tb.startYear IS NOT NULL
ORDER BY tb.startYear;

-- Genres
INSERT INTO dim_genre (genre_name)
SELECT DISTINCT TRIM(g.genre_name)
FROM public.stg_title_basics tb
CROSS JOIN LATERAL unnest(string_to_array(tb.genres, ',')) AS g(genre_name)
WHERE tb.genres IS NOT NULL
  AND TRIM(g.genre_name) <> ''
ORDER BY TRIM(g.genre_name);

-- People
INSERT INTO dim_person (
    nconst,
    primary_name,
    birth_year,
    birth_decade,
    death_year,
    is_alive,
    primary_profession
)
SELECT
    nb.nconst,
    nb.primaryName,
    nb.birthYear,
    CASE
        WHEN nb.birthYear IS NOT NULL THEN (nb.birthYear / 10) * 10
        ELSE NULL
    END AS birth_decade,
    nb.deathYear,
    CASE
        WHEN nb.deathYear IS NULL THEN TRUE
        ELSE FALSE
    END AS is_alive,
    nb.primaryProfession
FROM public.stg_name_basics nb
WHERE nb.nconst IS NOT NULL;

-- ============================================================
-- ETL - FACT TABLE
-- ============================================================

INSERT INTO fact_title (
    tconst,
    title_type_key,
    time_key,
    runtime_minutes,
    average_rating,
    num_votes,
    is_adult,
    cast_count,
    genre_count
)
SELECT
    tb.tconst,
    dtt.title_type_key,
    dt.time_key,
    tb.runtimeMinutes,
    tr.averageRating,
    tr.numVotes,
    CASE WHEN tb.isAdult = 1 THEN true ELSE false END,
    COALESCE(cs.cast_count, 0) AS cast_count,
    COALESCE(gs.genre_count, 0) AS genre_count
FROM public.stg_title_basics tb
LEFT JOIN dim_title_type dtt
    ON dtt.title_type = tb.titleType
LEFT JOIN dim_time dt
    ON dt.year = tb.startYear
LEFT JOIN public.stg_title_ratings tr
    ON tr.tconst = tb.tconst
LEFT JOIN (
    SELECT
        sp.tconst,
        COUNT(*) FILTER (WHERE sp.category IN ('actor', 'actress')) AS cast_count
    FROM public.stg_title_principals sp
    GROUP BY sp.tconst
) cs
    ON cs.tconst = tb.tconst
LEFT JOIN (
    SELECT
        tb2.tconst,
        COUNT(DISTINCT TRIM(g.genre_name)) AS genre_count
    FROM public.stg_title_basics tb2
    CROSS JOIN LATERAL unnest(string_to_array(tb2.genres, ',')) AS g(genre_name)
    WHERE tb2.genres IS NOT NULL
      AND TRIM(g.genre_name) <> ''
    GROUP BY tb2.tconst
) gs
    ON gs.tconst = tb.tconst
WHERE tb.tconst IS NOT NULL;

-- ============================================================
-- ETL - BRIDGE TITLE <-> GENRE
-- ============================================================

INSERT INTO bridge_title_genre (title_key, genre_key)
SELECT DISTINCT
    ft.title_key,
    dg.genre_key
FROM fact_title ft
JOIN public.stg_title_basics tb
    ON tb.tconst = ft.tconst
CROSS JOIN LATERAL unnest(string_to_array(tb.genres, ',')) AS g(genre_name)
JOIN dim_genre dg
    ON dg.genre_name = TRIM(g.genre_name)
WHERE tb.genres IS NOT NULL
  AND TRIM(g.genre_name) <> '';

-- ============================================================
-- ETL - BRIDGE TITLE <-> PERSON FROM PRINCIPALS
-- ============================================================

INSERT INTO bridge_title_person (title_key, person_key, role_category, ordering)
SELECT DISTINCT
    ft.title_key,
    dp.person_key,
    sp.category,
    sp.ordering
FROM public.stg_title_principals sp
JOIN fact_title ft
    ON ft.tconst = sp.tconst
JOIN dim_person dp
    ON dp.nconst = sp.nconst
WHERE sp.nconst IS NOT NULL
  AND sp.category IS NOT NULL
  AND sp.ordering IS NOT NULL;

-- ============================================================
-- ETL - BRIDGE TITLE <-> PERSON FROM CREW
-- ordering = 0 for directors/writers since stg_title_crew
-- does not provide billing order
-- ============================================================

INSERT INTO bridge_title_person (title_key, person_key, role_category, ordering)
SELECT DISTINCT
    ft.title_key,
    dp.person_key,
    crew.role_category,
    0 AS ordering
FROM (
    SELECT
        tc.tconst,
        TRIM(unnest(string_to_array(tc.directors, ','))) AS nconst,
        'director'::VARCHAR(50) AS role_category
    FROM public.stg_title_crew tc
    WHERE tc.directors IS NOT NULL

    UNION ALL

    SELECT
        tc.tconst,
        TRIM(unnest(string_to_array(tc.writers, ','))) AS nconst,
        'writer'::VARCHAR(50) AS role_category
    FROM public.stg_title_crew tc
    WHERE tc.writers IS NOT NULL
) crew
JOIN fact_title ft
    ON ft.tconst = crew.tconst
JOIN dim_person dp
    ON dp.nconst = crew.nconst
WHERE crew.nconst <> ''
ON CONFLICT DO NOTHING;

-- ============================================================
-- INDEXES - OLAP / LAB 4 FOCUSED
-- ============================================================

-- Time dimension
CREATE INDEX idx_dim_time_decade
ON dim_time (decade);

CREATE INDEX idx_dim_time_year
ON dim_time (year);

-- Fact table
CREATE INDEX idx_fact_title_time
ON fact_title (time_key);

CREATE INDEX idx_fact_title_type
ON fact_title (title_type_key);

CREATE INDEX idx_fact_title_rating
ON fact_title (average_rating)
WHERE average_rating IS NOT NULL;

CREATE INDEX idx_fact_title_num_votes
ON fact_title (num_votes)
WHERE num_votes IS NOT NULL;

CREATE INDEX idx_fact_title_rating_votes
ON fact_title (average_rating, num_votes)
WHERE average_rating IS NOT NULL AND num_votes IS NOT NULL;

-- Genre bridge
CREATE INDEX idx_bridge_genre_reverse
ON bridge_title_genre (genre_key, title_key);

-- Person bridge
CREATE INDEX idx_bridge_person_reverse
ON bridge_title_person (person_key, title_key);

CREATE INDEX idx_bridge_person_role
ON bridge_title_person (role_category, person_key);

-- Important contest index:
CREATE INDEX idx_bridge_person_role_title_person
ON bridge_title_person (role_category, title_key, person_key);

-- Partial index: titles rated >= 8.0, for Q2 (actors in highly rated titles)
CREATE INDEX idx_fact_title_high_rated
ON fact_title (title_key)
WHERE average_rating >= 8.0;

-- Partial index: actors/actresses only, for Q2 and Q10 (career score)
CREATE INDEX idx_bridge_person_actor_role
ON bridge_title_person (person_key, title_key)
WHERE role_category IN ('actor', 'actress');