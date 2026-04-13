-- ============================================================
-- GROUP 12 OLTP - COMPLETED VERSION
-- ============================================================

CREATE SCHEMA IF NOT EXISTS group_12_oltp;
SET search_path TO group_12_oltp, public;

-- Needed for trigram title search
CREATE EXTENSION IF NOT EXISTS pg_trgm;

-- ============================================================
-- CLEAN
-- ============================================================

DROP TRIGGER IF EXISTS trg_titles_refresh_title_display ON titles;
DROP TRIGGER IF EXISTS trg_ratings_refresh_title_display ON ratings;
DROP TRIGGER IF EXISTS trg_title_cast_refresh_title_display ON title_cast;
DROP TRIGGER IF EXISTS trg_title_crew_refresh_title_display ON title_crew;
DROP TRIGGER IF EXISTS trg_people_refresh_person_display ON people;
DROP TRIGGER IF EXISTS trg_title_cast_refresh_person_display ON title_cast;
DROP TRIGGER IF EXISTS trg_title_crew_refresh_person_display ON title_crew;

DROP FUNCTION IF EXISTS refresh_title_display_row(VARCHAR);
DROP FUNCTION IF EXISTS refresh_person_display_row(VARCHAR);
DROP FUNCTION IF EXISTS trg_refresh_title_display_from_titles();
DROP FUNCTION IF EXISTS trg_refresh_title_display_from_ratings();
DROP FUNCTION IF EXISTS trg_refresh_title_display_from_cast();
DROP FUNCTION IF EXISTS trg_refresh_title_display_from_crew();
DROP FUNCTION IF EXISTS trg_refresh_person_display_from_people();
DROP FUNCTION IF EXISTS trg_refresh_person_display_from_cast();
DROP FUNCTION IF EXISTS trg_refresh_person_display_from_crew();

DROP TABLE IF EXISTS title_display CASCADE;
DROP TABLE IF EXISTS person_display CASCADE;
DROP TABLE IF EXISTS title_cast CASCADE;
DROP TABLE IF EXISTS title_crew CASCADE;
DROP TABLE IF EXISTS title_genres CASCADE;
DROP TABLE IF EXISTS genres CASCADE;
DROP TABLE IF EXISTS ratings CASCADE;
DROP TABLE IF EXISTS episodes CASCADE;
DROP TABLE IF EXISTS people CASCADE;
DROP TABLE IF EXISTS titles CASCADE;

-- ============================================================
-- CORE TABLES
-- ============================================================

CREATE TABLE titles (
    tconst VARCHAR(12) PRIMARY KEY,
    primary_title TEXT NOT NULL,
    original_title TEXT,
    title_type VARCHAR(20) NOT NULL,
    is_adult BOOLEAN,
    start_year INTEGER,
    end_year INTEGER,
    runtime_minutes INTEGER,
    CHECK (start_year IS NULL OR start_year >= 1800),
    CHECK (end_year IS NULL OR start_year IS NULL OR end_year >= start_year),
    CHECK (runtime_minutes IS NULL OR runtime_minutes >= 0)
);

CREATE TABLE people (
    nconst VARCHAR(12) PRIMARY KEY,
    primary_name TEXT NOT NULL,
    birth_year INTEGER,
    death_year INTEGER,
    primary_professions TEXT[],
    known_for_titles TEXT
);

CREATE TABLE genres (
    id SERIAL PRIMARY KEY,
    name VARCHAR(50) UNIQUE NOT NULL
);

CREATE TABLE title_genres (
    title_id VARCHAR(12) NOT NULL REFERENCES titles(tconst) ON DELETE CASCADE,
    genre_id INTEGER NOT NULL REFERENCES genres(id) ON DELETE CASCADE,
    PRIMARY KEY (title_id, genre_id)
);

CREATE TABLE title_cast (
    title_id VARCHAR(12) NOT NULL REFERENCES titles(tconst) ON DELETE CASCADE,
    person_id VARCHAR(12) NOT NULL REFERENCES people(nconst) ON DELETE CASCADE,
    ordering INTEGER NOT NULL,
    category VARCHAR(50),
    job TEXT,
    characters TEXT,
    PRIMARY KEY (title_id, person_id, ordering)
);

CREATE TABLE title_crew (
    title_id VARCHAR(12) NOT NULL REFERENCES titles(tconst) ON DELETE CASCADE,
    person_id VARCHAR(12) NOT NULL REFERENCES people(nconst) ON DELETE CASCADE,
    role VARCHAR(20) NOT NULL,
    PRIMARY KEY (title_id, person_id, role)
);

CREATE TABLE ratings (
    tconst VARCHAR(12) PRIMARY KEY REFERENCES titles(tconst) ON DELETE CASCADE,
    average_rating NUMERIC(3,1),
    num_votes INTEGER,
    CHECK (average_rating IS NULL OR (average_rating >= 0 AND average_rating <= 10)),
    CHECK (num_votes IS NULL OR num_votes >= 0)
);

CREATE TABLE episodes (
    tconst VARCHAR(12) PRIMARY KEY REFERENCES titles(tconst) ON DELETE CASCADE,
    parent_tconst VARCHAR(12) REFERENCES titles(tconst) ON DELETE CASCADE,
    season_number INTEGER,
    episode_number INTEGER,
    CHECK (season_number IS NULL OR season_number >= 0),
    CHECK (episode_number IS NULL OR episode_number >= 0)
);

-- ============================================================
-- MIGRATION FROM STAGING
-- ============================================================

-- TITLES
INSERT INTO titles (
    tconst, primary_title, original_title, title_type,
    is_adult, start_year, end_year, runtime_minutes
)
SELECT
    tconst,
    primaryTitle,
    originalTitle,
    titleType,
    CASE WHEN isAdult = 1 THEN true ELSE false END,
    startYear,
    endYear,
    runtimeMinutes
FROM stg_title_basics
WHERE tconst IS NOT NULL;

-- PEOPLE
INSERT INTO people (
    nconst, primary_name, birth_year, death_year,
    primary_professions, known_for_titles
)
SELECT
    nconst,
    COALESCE(primaryName, 'Unknown'),
    birthYear,
    deathYear,
    string_to_array(primaryProfession, ','),
    knownForTitles
FROM stg_name_basics
WHERE nconst IS NOT NULL;

-- RATINGS
INSERT INTO ratings (tconst, average_rating, num_votes)
SELECT
    r.tconst,
    r.averageRating,
    r.numVotes
FROM stg_title_ratings r
JOIN titles t ON t.tconst = r.tconst;

-- GENRES
INSERT INTO genres (name)
SELECT DISTINCT TRIM(g.genre_name)
FROM stg_title_basics tb
CROSS JOIN LATERAL unnest(string_to_array(tb.genres, ',')) AS g(genre_name)
WHERE tb.genres IS NOT NULL
  AND TRIM(g.genre_name) <> ''
ORDER BY TRIM(g.genre_name);

-- TITLE_GENRES
INSERT INTO title_genres (title_id, genre_id)
SELECT
    tb.tconst,
    g.id
FROM stg_title_basics tb
CROSS JOIN LATERAL unnest(string_to_array(tb.genres, ',')) AS x(genre_name)
JOIN genres g
    ON g.name = TRIM(x.genre_name)
JOIN titles t
    ON t.tconst = tb.tconst
WHERE tb.genres IS NOT NULL
  AND TRIM(x.genre_name) <> '';

-- TITLE_CAST
INSERT INTO title_cast (
    title_id, person_id, ordering, category, job, characters
)
SELECT
    sp.tconst,
    sp.nconst,
    sp.ordering,
    sp.category,
    sp.job,
    sp.characters
FROM stg_title_principals sp
JOIN titles t ON t.tconst = sp.tconst
JOIN people p ON p.nconst = sp.nconst
WHERE sp.tconst IS NOT NULL
  AND sp.nconst IS NOT NULL
  AND sp.ordering IS NOT NULL;

-- TITLE_CREW
INSERT INTO title_crew (title_id, person_id, role)
SELECT
    c.tconst,
    c.person_id,
    c.role
FROM (
    SELECT
        tconst,
        TRIM(unnest(string_to_array(directors, ','))) AS person_id,
        'director'::VARCHAR(20) AS role
    FROM stg_title_crew
    WHERE directors IS NOT NULL

    UNION ALL

    SELECT
        tconst,
        TRIM(unnest(string_to_array(writers, ','))) AS person_id,
        'writer'::VARCHAR(20) AS role
    FROM stg_title_crew
    WHERE writers IS NOT NULL
) c
JOIN titles t ON t.tconst = c.tconst
JOIN people p ON p.nconst = c.person_id
WHERE c.person_id <> '';

-- EPISODES
INSERT INTO episodes (
    tconst, parent_tconst, season_number, episode_number
)
SELECT
    e.tconst,
    e.parentTconst,
    e.seasonNumber,
    e.episodeNumber
FROM stg_title_episode e
JOIN titles t1 ON t1.tconst = e.tconst
LEFT JOIN titles t2 ON t2.tconst = e.parentTconst;

-- ============================================================
-- DISPLAY TABLES
-- ============================================================

CREATE TABLE title_display (
    tconst VARCHAR(12) PRIMARY KEY,
    primary_title TEXT NOT NULL,
    original_title TEXT,
    title_type VARCHAR(20),
    start_year INTEGER,
    end_year INTEGER,
    runtime_minutes INTEGER,
    is_adult BOOLEAN,
    genres TEXT[],
    average_rating NUMERIC(3,1),
    num_votes INTEGER,
    top_cast JSONB,
    directors TEXT[],
    writers TEXT[]
);

CREATE TABLE person_display (
    nconst VARCHAR(12) PRIMARY KEY,
    primary_name TEXT NOT NULL,
    birth_year INTEGER,
    death_year INTEGER,
    primary_professions TEXT[],
    filmography JSONB,
    known_for JSONB
);

-- ============================================================
-- INITIAL POPULATION OF DISPLAY TABLES
-- ============================================================

INSERT INTO title_display (
    tconst, primary_title, original_title, title_type,
    start_year, end_year, runtime_minutes, is_adult,
    genres, average_rating, num_votes, top_cast, directors, writers
)
SELECT
    t.tconst,
    t.primary_title,
    t.original_title,
    t.title_type,
    t.start_year,
    t.end_year,
    t.runtime_minutes,
    t.is_adult,

    COALESCE(
        ARRAY(
            SELECT g.name
            FROM title_genres tg
            JOIN genres g ON g.id = tg.genre_id
            WHERE tg.title_id = t.tconst
            ORDER BY g.name
        ),
        ARRAY[]::TEXT[]
    ) AS genres,

    r.average_rating,
    r.num_votes,

    COALESCE(
        (
            SELECT jsonb_agg(
                jsonb_build_object(
                    'nconst', p.nconst,
                    'name', p.primary_name,
                    'category', tc.category,
                    'job', tc.job,
                    'characters', tc.characters,
                    'ordering', tc.ordering
                )
                ORDER BY tc.ordering
            )
            FROM (
                SELECT *
                FROM title_cast tc2
                WHERE tc2.title_id = t.tconst
                ORDER BY tc2.ordering
                LIMIT 10
            ) tc
            JOIN people p ON p.nconst = tc.person_id
        ),
        '[]'::jsonb
    ) AS top_cast,

    COALESCE(
        ARRAY(
            SELECT DISTINCT p.primary_name
            FROM title_crew tc
            JOIN people p ON p.nconst = tc.person_id
            WHERE tc.title_id = t.tconst
              AND tc.role = 'director'
            ORDER BY p.primary_name
        ),
        ARRAY[]::TEXT[]
    ) AS directors,

    COALESCE(
        ARRAY(
            SELECT DISTINCT p.primary_name
            FROM title_crew tc
            JOIN people p ON p.nconst = tc.person_id
            WHERE tc.title_id = t.tconst
              AND tc.role = 'writer'
            ORDER BY p.primary_name
        ),
        ARRAY[]::TEXT[]
    ) AS writers

FROM titles t
LEFT JOIN ratings r ON r.tconst = t.tconst;

INSERT INTO person_display (
    nconst, primary_name, birth_year, death_year,
    primary_professions, filmography, known_for
)
SELECT
    p.nconst,
    p.primary_name,
    p.birth_year,
    p.death_year,
    p.primary_professions,

    COALESCE(
        (
            SELECT jsonb_agg(
                jsonb_build_object(
                    'tconst', t.tconst,
                    'title', t.primary_title,
                    'year', t.start_year,
                    'role', x.role_label,
                    'rating', r.average_rating
                )
                ORDER BY t.start_year DESC NULLS LAST, t.primary_title
            )
            FROM (
                SELECT
                    tc.title_id AS tconst,
                    COALESCE(tc.category, 'cast') AS role_label
                FROM title_cast tc
                WHERE tc.person_id = p.nconst

                UNION ALL

                SELECT
                    tc2.title_id AS tconst,
                    tc2.role AS role_label
                FROM title_crew tc2
                WHERE tc2.person_id = p.nconst
            ) x
            JOIN titles t ON t.tconst = x.tconst
            LEFT JOIN ratings r ON r.tconst = t.tconst
        ),
        '[]'::jsonb
    ) AS filmography,

    COALESCE(
        (
            SELECT jsonb_agg(
                jsonb_build_object(
                    'tconst', t2.tconst,
                    'title', t2.primary_title,
                    'year', t2.start_year,
                    'rating', r2.average_rating
                )
                ORDER BY t2.start_year DESC NULLS LAST, t2.primary_title
            )
            FROM unnest(string_to_array(p.known_for_titles, ',')) AS k(tconst)
            JOIN titles t2 ON t2.tconst = k.tconst
            LEFT JOIN ratings r2 ON r2.tconst = t2.tconst
        ),
        '[]'::jsonb
    ) AS known_for

FROM people p;

-- ============================================================
-- REFRESH FUNCTIONS
-- ============================================================

CREATE OR REPLACE FUNCTION refresh_title_display_row(p_tconst VARCHAR)
RETURNS VOID AS $$
BEGIN
    DELETE FROM title_display
    WHERE tconst = p_tconst;

    INSERT INTO title_display (
        tconst, primary_title, original_title, title_type,
        start_year, end_year, runtime_minutes, is_adult,
        genres, average_rating, num_votes, top_cast, directors, writers
    )
    SELECT
        t.tconst,
        t.primary_title,
        t.original_title,
        t.title_type,
        t.start_year,
        t.end_year,
        t.runtime_minutes,
        t.is_adult,

        COALESCE(
            ARRAY(
                SELECT g.name
                FROM title_genres tg
                JOIN genres g ON g.id = tg.genre_id
                WHERE tg.title_id = t.tconst
                ORDER BY g.name
            ),
            ARRAY[]::TEXT[]
        ),

        r.average_rating,
        r.num_votes,

        COALESCE(
            (
                SELECT jsonb_agg(
                    jsonb_build_object(
                        'nconst', p.nconst,
                        'name', p.primary_name,
                        'category', tc.category,
                        'job', tc.job,
                        'characters', tc.characters,
                        'ordering', tc.ordering
                    )
                    ORDER BY tc.ordering
                )
                FROM (
                    SELECT *
                    FROM title_cast tc2
                    WHERE tc2.title_id = t.tconst
                    ORDER BY tc2.ordering
                    LIMIT 10
                ) tc
                JOIN people p ON p.nconst = tc.person_id
            ),
            '[]'::jsonb
        ),

        COALESCE(
            ARRAY(
                SELECT DISTINCT p.primary_name
                FROM title_crew tc
                JOIN people p ON p.nconst = tc.person_id
                WHERE tc.title_id = t.tconst
                  AND tc.role = 'director'
                ORDER BY p.primary_name
            ),
            ARRAY[]::TEXT[]
        ),

        COALESCE(
            ARRAY(
                SELECT DISTINCT p.primary_name
                FROM title_crew tc
                JOIN people p ON p.nconst = tc.person_id
                WHERE tc.title_id = t.tconst
                  AND tc.role = 'writer'
                ORDER BY p.primary_name
            ),
            ARRAY[]::TEXT[]
        )
    FROM titles t
    LEFT JOIN ratings r ON r.tconst = t.tconst
    WHERE t.tconst = p_tconst;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION refresh_person_display_row(p_nconst VARCHAR)
RETURNS VOID AS $$
BEGIN
    DELETE FROM person_display
    WHERE nconst = p_nconst;

    INSERT INTO person_display (
        nconst, primary_name, birth_year, death_year,
        primary_professions, filmography, known_for
    )
    SELECT
        p.nconst,
        p.primary_name,
        p.birth_year,
        p.death_year,
        p.primary_professions,

        COALESCE(
            (
                SELECT jsonb_agg(
                    jsonb_build_object(
                        'tconst', t.tconst,
                        'title', t.primary_title,
                        'year', t.start_year,
                        'role', x.role_label,
                        'rating', r.average_rating
                    )
                    ORDER BY t.start_year DESC NULLS LAST, t.primary_title
                )
                FROM (
                    SELECT
                        tc.title_id AS tconst,
                        COALESCE(tc.category, 'cast') AS role_label
                    FROM title_cast tc
                    WHERE tc.person_id = p.nconst

                    UNION ALL

                    SELECT
                        tc2.title_id AS tconst,
                        tc2.role AS role_label
                    FROM title_crew tc2
                    WHERE tc2.person_id = p.nconst
                ) x
                JOIN titles t ON t.tconst = x.tconst
                LEFT JOIN ratings r ON r.tconst = t.tconst
            ),
            '[]'::jsonb
        ),

        COALESCE(
            (
                SELECT jsonb_agg(
                    jsonb_build_object(
                        'tconst', t2.tconst,
                        'title', t2.primary_title,
                        'year', t2.start_year,
                        'rating', r2.average_rating
                    )
                    ORDER BY t2.start_year DESC NULLS LAST, t2.primary_title
                )
                FROM unnest(string_to_array(p.known_for_titles, ',')) AS k(tconst)
                JOIN titles t2 ON t2.tconst = k.tconst
                LEFT JOIN ratings r2 ON r2.tconst = t2.tconst
            ),
            '[]'::jsonb
        )
    FROM people p
    WHERE p.nconst = p_nconst;
END;
$$ LANGUAGE plpgsql;

-- ============================================================
-- TRIGGER FUNCTIONS
-- ============================================================

CREATE OR REPLACE FUNCTION trg_refresh_title_display_from_titles()
RETURNS TRIGGER AS $$
BEGIN
    PERFORM refresh_title_display_row(NEW.tconst);
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION trg_refresh_title_display_from_ratings()
RETURNS TRIGGER AS $$
BEGIN
    PERFORM refresh_title_display_row(NEW.tconst);
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION trg_refresh_title_display_from_cast()
RETURNS TRIGGER AS $$
BEGIN
    PERFORM refresh_title_display_row(NEW.title_id);
    PERFORM refresh_person_display_row(NEW.person_id);
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION trg_refresh_title_display_from_crew()
RETURNS TRIGGER AS $$
BEGIN
    PERFORM refresh_title_display_row(NEW.title_id);
    PERFORM refresh_person_display_row(NEW.person_id);
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION trg_refresh_person_display_from_people()
RETURNS TRIGGER AS $$
BEGIN
    PERFORM refresh_person_display_row(NEW.nconst);
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION trg_refresh_person_display_from_cast()
RETURNS TRIGGER AS $$
BEGIN
    PERFORM refresh_person_display_row(NEW.person_id);
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION trg_refresh_person_display_from_crew()
RETURNS TRIGGER AS $$
BEGIN
    PERFORM refresh_person_display_row(NEW.person_id);
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- ============================================================
-- TRIGGERS
-- ============================================================

CREATE TRIGGER trg_titles_refresh_title_display
AFTER INSERT OR UPDATE ON titles
FOR EACH ROW
EXECUTE FUNCTION trg_refresh_title_display_from_titles();

CREATE TRIGGER trg_ratings_refresh_title_display
AFTER INSERT OR UPDATE ON ratings
FOR EACH ROW
EXECUTE FUNCTION trg_refresh_title_display_from_ratings();

CREATE TRIGGER trg_title_cast_refresh_title_display
AFTER INSERT OR UPDATE ON title_cast
FOR EACH ROW
EXECUTE FUNCTION trg_refresh_title_display_from_cast();

CREATE TRIGGER trg_title_crew_refresh_title_display
AFTER INSERT OR UPDATE ON title_crew
FOR EACH ROW
EXECUTE FUNCTION trg_refresh_title_display_from_crew();

CREATE TRIGGER trg_people_refresh_person_display
AFTER INSERT OR UPDATE ON people
FOR EACH ROW
EXECUTE FUNCTION trg_refresh_person_display_from_people();

CREATE TRIGGER trg_title_cast_refresh_person_display
AFTER INSERT OR UPDATE ON title_cast
FOR EACH ROW
EXECUTE FUNCTION trg_refresh_person_display_from_cast();

CREATE TRIGGER trg_title_crew_refresh_person_display
AFTER INSERT OR UPDATE ON title_crew
FOR EACH ROW
EXECUTE FUNCTION trg_refresh_person_display_from_crew();

-- ============================================================
-- INDEXES FOR OLTP ACCESS PATTERNS
-- ============================================================

-- Search by title
CREATE INDEX idx_titles_search
ON titles USING gin (primary_title gin_trgm_ops);

CREATE INDEX idx_titles_prefix
ON titles (primary_title varchar_pattern_ops);

-- Browse by genre
CREATE INDEX idx_title_genres_genre
ON title_genres (genre_id);

-- Browse by year + type
CREATE INDEX idx_titles_type_year
ON titles (title_type, start_year DESC);

-- Top rated
CREATE INDEX idx_ratings_top
ON ratings (average_rating DESC)
WHERE num_votes > 10000;

-- Episode lookup
CREATE INDEX idx_episodes_parent
ON episodes (parent_tconst, season_number, episode_number);

-- Person/title reverse lookups
CREATE INDEX idx_title_cast_person
ON title_cast (person_id, title_id);

CREATE INDEX idx_title_crew_person
ON title_crew (person_id, title_id);

CREATE INDEX idx_title_cast_title
ON title_cast (title_id, ordering);

CREATE INDEX idx_title_crew_title_role
ON title_crew (title_id, role);

-- Helpful for display-table browsing/search too
CREATE INDEX idx_title_display_prefix
ON title_display (primary_title varchar_pattern_ops);

CREATE INDEX idx_title_display_type_year
ON title_display (title_type, start_year DESC);

CREATE INDEX idx_title_display_votes
ON title_display (num_votes DESC);

-- GIN index for genre array membership checks (Q8: 'Horror' = ANY(genres))
CREATE INDEX idx_title_display_genres
ON title_display USING gin (genres);

-- Partial index on rating for sort/filter queries (Q4, Q8)
CREATE INDEX idx_title_display_rating
ON title_display (average_rating DESC)
WHERE average_rating IS NOT NULL;

-- Covering index for Q4: top movies by year/type/votes/rating in one scan
CREATE INDEX idx_title_display_type_year_votes_rating
ON title_display (title_type, start_year, num_votes DESC, average_rating DESC)
WHERE num_votes IS NOT NULL;
