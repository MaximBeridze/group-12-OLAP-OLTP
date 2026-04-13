-- ============================================================
-- IMDb Dataset Import Script
-- Author: Alex (last day was Friday)
-- "Should be pretty straightforward, it's just COPY commands"
-- ============================================================

-- Clean start
DROP TABLE IF EXISTS stg_title_principals CASCADE;
DROP TABLE IF EXISTS stg_title_episode CASCADE;
DROP TABLE IF EXISTS stg_title_crew CASCADE;
DROP TABLE IF EXISTS stg_title_ratings CASCADE;
DROP TABLE IF EXISTS stg_title_basics CASCADE;
DROP TABLE IF EXISTS stg_name_basics CASCADE;
\encoding UTF8

-- ============================================================
-- Table: stg_title_basics
-- Core title information. tconst is like 'tt0000001'.
-- ============================================================
CREATE TABLE stg_title_basics (
    tconst          VARCHAR(12) NOT NULL,      -- unique title identifier
    titleType       VARCHAR(20),
    primaryTitle    TEXT,                 -- title used for display
    originalTitle   TEXT,
    isAdult         BOOLEAN,                      -- 0 or 1, boolean is fine
    startYear       INTEGER,                     -- year of release
    endYear         INTEGER,                     -- for TV series, when it ended
    runtimeMinutes  INTEGER,                     -- duration in minutes
    genres          TEXT                          -- comma-separated genres
);

-- ============================================================
-- Table: stg_title_ratings
-- Ratings are always linked to a title, so we use a foreign key
-- ============================================================
CREATE TABLE stg_title_ratings (
    tconst          VARCHAR(12),
    averageRating   DECIMAL(3,1),                      -- rating from 1 to 10
    numVotes        INTEGER                     -- number of votes
);

-- ============================================================
-- Table: stg_name_basics
-- People in the industry. birthYear/deathYear are full dates.
-- ============================================================
CREATE TABLE stg_name_basics (
    nconst              VARCHAR(12) NOT NULL,      -- unique name identifier
    primaryName         TEXT,
    birthYear           INTEGER,                     -- birth date
    deathYear           INTEGER,                     -- death date (NULL if alive)
    primaryProfession   TEXT,                     -- comma-separated
    knownForTitles      TEXT                      -- array of tconst values
);

-- ============================================================
-- Table: stg_title_principals
-- Who did what in which title. Links to both titles and people.
-- ============================================================
CREATE TABLE stg_title_principals (
    tconst      VARCHAR(12),
    ordering    INTEGER,
    nconst      VARCHAR(12),
    category    VARCHAR(50),
    job         TEXT,
    characters  TEXT
);

-- ============================================================
-- Table: stg_title_episode
-- Maps episodes to their parent series
-- ============================================================
CREATE TABLE stg_title_episode (
    tconst          VARCHAR(12),
    parentTconst    VARCHAR(12),
    seasonNumber    INTEGER,
    episodeNumber   INTEGER
);

-- ============================================================
-- Table: stg_title_crew
-- Directors and writers per title (comma-separated nconst lists)
-- ============================================================
CREATE TABLE stg_title_crew (
    tconst      VARCHAR(12),
    directors   TEXT,
    writers     TEXT
);

-- ============================================================
-- IMPORT DATA
-- Using COPY for maximum performance.
-- Files are in /data/imdb/, tab-separated with headers.
-- ============================================================

-- Import titles first (other tables reference them)
\echo 'Importing title.basics...'
\copy stg_title_basics FROM './data/imdb/title.basics.tsv' WITH (FORMAT csv, DELIMITER E'\t', HEADER true, NULL '\N', QUOTE E'\b');

-- Import ratings
\echo 'Importing title.ratings...'
\copy stg_title_ratings FROM './data/imdb/title.ratings.tsv' WITH (FORMAT csv, DELIMITER E'\t', HEADER true, NULL '\N', QUOTE E'\b');

-- Import people
\echo 'Importing name.basics...'
\copy stg_name_basics FROM './data/imdb/name.basics.tsv' WITH (FORMAT csv, DELIMITER E'\t', HEADER true, NULL '\N', QUOTE E'\b');

-- Import cast & crew associations
\echo 'Importing title.principals...'
\copy stg_title_principals FROM './data/imdb/title.principals.tsv' WITH (FORMAT csv, DELIMITER E'\t', HEADER true, NULL '\N', QUOTE E'\b');

-- Import episode mappings
\echo 'Importing title.episode...'
\copy stg_title_episode FROM './data/imdb/title.episode.tsv' WITH (FORMAT csv, DELIMITER E'\t', HEADER true, NULL '\N', QUOTE E'\b');

-- Import crew (directors/writers)
\echo 'Importing title.crew...'
\copy stg_title_crew FROM './data/imdb/title.crew.tsv' WITH (FORMAT csv, DELIMITER E'\t', HEADER true, NULL '\N', QUOTE E'\b');

-- ============================================================
-- Done! Verify row counts.
-- ============================================================
\echo 'Import complete!'
SELECT 'stg_title_basics' AS table_name, COUNT(*) FROM stg_title_basics
UNION ALL
SELECT 'stg_title_ratings', COUNT(*) FROM stg_title_ratings
UNION ALL
SELECT 'stg_name_basics', COUNT(*) FROM stg_name_basics
UNION ALL
SELECT 'stg_title_principals', COUNT(*) FROM stg_title_principals
UNION ALL
SELECT 'stg_title_episode', COUNT(*) FROM stg_title_episode
UNION ALL
SELECT 'stg_title_crew', COUNT(*) FROM stg_title_crew;