"""
watch_progress.py — Live Aurora progress monitor for the bulk import.

Shows every REFRESH_INTERVAL seconds:
  • Active queries on the cluster (all sessions, not just ours)
  • CREATE INDEX / ANALYZE / VACUUM progress views
  • Row counts and sizes for both group_01 schemas
  • Any blocking locks

Usage:
    python watch_progress.py          # refresh every 3s
    python watch_progress.py 5        # refresh every 5s
"""

import os
import sys
import time
import textwrap

import boto3
import psycopg2
import psycopg2.extras

# ── load environment variables ────────────────────────────────────────────────
def load_env_file(path: str = '.env') -> None:
    if not os.path.exists(path):
        return

    with open(path, 'r', encoding='utf-8') as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith('#'):
                continue
            if '=' not in line:
                continue
            key, value = line.split('=', 1)
            key = key.strip()
            value = value.strip().strip('"').strip("'")
            if key and value and key not in os.environ:
                os.environ[key] = value

load_env_file()

# ── credentials from environment ──────────────────────────────────────────────
USER       = os.environ.get('DB_USER', 'group_12')
ACCESS_KEY = os.environ.get('AWS_ACCESS_KEY_ID')
SECRET_KEY = os.environ.get('AWS_SECRET_ACCESS_KEY')
HOST       = 'database-rdbms-for-production.cluster-c9wi2004k50i.eu-west-3.rds.amazonaws.com'
PORT       = 5432
DB         = 'postgres'
REGION     = 'eu-west-3'

if not ACCESS_KEY or not SECRET_KEY:
    raise SystemExit(
        'Missing AWS credentials. Set AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY in .env or environment.'
    )

REFRESH_INTERVAL = int(sys.argv[1]) if len(sys.argv) > 1 else 3
SCHEMAS = ('group_12_oltp', 'group_12_olap')

# ── queries ───────────────────────────────────────────────────────────────────

# Active sessions — pg_stat_activity is visible to all users for their own rows;
# pg_monitor role (granted on Aurora by default to IAM users) exposes all sessions.
Q_ACTIVITY = """
SELECT
    pid,
    usename,
    state,
    wait_event_type,
    wait_event,
    EXTRACT(epoch FROM now() - query_start)::int AS secs,
    LEFT(regexp_replace(query, '\\s+', ' ', 'g'), 100) AS query_snippet
FROM pg_stat_activity
WHERE state <> 'idle'
  AND query NOT ILIKE '%pg_stat_activity%'
ORDER BY query_start NULLS LAST
"""

# CREATE INDEX progress (PostgreSQL 12+, Aurora PG 13+)
Q_INDEX_PROGRESS = """
SELECT
    schemaname,
    relname        AS table_name,
    index_relname  AS index_name,
    phase,
    blocks_done,
    blocks_total,
    CASE WHEN blocks_total > 0
         THEN ROUND(100.0 * blocks_done / blocks_total, 1)
    END            AS pct_blocks,
    tuples_done,
    tuples_total,
    CASE WHEN tuples_total > 0
         THEN ROUND(100.0 * tuples_done / tuples_total, 1)
    END            AS pct_tuples
FROM pg_stat_progress_create_index
ORDER BY schemaname, relname
"""

# ANALYZE progress
Q_ANALYZE_PROGRESS = """
SELECT
    schemaname,
    relname AS table_name,
    phase,
    sample_blks_scanned,
    sample_blks_total,
    CASE WHEN sample_blks_total > 0
         THEN ROUND(100.0 * sample_blks_scanned / sample_blks_total, 1)
    END AS pct
FROM pg_stat_progress_analyze
"""

# VACUUM / autovacuum progress
Q_VACUUM_PROGRESS = """
SELECT
    schemaname,
    relname AS table_name,
    phase,
    heap_blks_scanned,
    heap_blks_total,
    CASE WHEN heap_blks_total > 0
         THEN ROUND(100.0 * heap_blks_scanned / heap_blks_total, 1)
    END AS pct
FROM pg_stat_progress_vacuum
"""

# Table row counts + sizes for our schemas
Q_TABLE_SIZES = """
SELECT
    schemaname,
    relname                                                         AS table_name,
    n_live_tup                                                      AS live_rows,
    pg_size_pretty(pg_relation_size(schemaname||'.'||relname))      AS table_size,
    pg_size_pretty(pg_total_relation_size(schemaname||'.'||relname)) AS total_size
FROM pg_stat_user_tables
WHERE schemaname = ANY(%s)
ORDER BY schemaname, relname
"""

# Blocking locks — shows waiter → blocker pairs
Q_LOCKS = """
SELECT
    blocked.pid                         AS waiting_pid,
    blocked.usename                     AS waiting_user,
    LEFT(blocked.query, 60)             AS waiting_query,
    blocking.pid                        AS blocking_pid,
    blocking.usename                    AS blocking_user,
    LEFT(blocking.query, 60)            AS blocking_query
FROM pg_stat_activity AS blocked
JOIN pg_stat_activity AS blocking
  ON blocking.pid = ANY(pg_blocking_pids(blocked.pid))
WHERE blocked.cardinality(pg_blocking_pids(blocked.pid)) > 0
"""

# ── helpers ───────────────────────────────────────────────────────────────────

def get_token():
    session = boto3.Session(
        aws_access_key_id=ACCESS_KEY,
        aws_secret_access_key=SECRET_KEY,
        region_name=REGION,
    )
    return session.client('rds').generate_db_auth_token(
        DBHostname=HOST, Port=PORT, DBUsername=USER, Region=REGION,
    )


def connect():
    return psycopg2.connect(
        host=HOST, port=PORT, dbname=DB, user=USER,
        password=get_token(), sslmode='require',
        keepalives=1, keepalives_idle=30,
        keepalives_interval=10, keepalives_count=5,
        connect_timeout=10,
    )


def fetch(cur, sql, params=None):
    try:
        cur.execute(sql, params)
        return cur.fetchall(), [d.name for d in cur.description]
    except Exception as e:
        return [], []


def clear():
    os.system('clear' if os.name != 'nt' else 'cls')


def bar(pct, width=20):
    if pct is None:
        return '[' + '?' * width + ']'
    filled = int(width * pct / 100)
    return '[' + '#' * filled + '-' * (width - filled) + f'] {pct:5.1f}%'


def fmt_secs(s):
    if s is None:
        return '–'
    s = int(s)
    if s < 60:
        return f'{s}s'
    if s < 3600:
        return f'{s // 60}m {s % 60}s'
    return f'{s // 3600}h {(s % 3600) // 60}m'


def section(title):
    print(f'\n\033[1;36m── {title} \033[0m' + '─' * max(0, 70 - len(title)))


def print_table(rows, cols, col_widths=None):
    if not rows:
        print('  (none)')
        return
    if col_widths is None:
        col_widths = [max(len(str(c)), max(len(str(r[i])) for r in rows))
                      for i, c in enumerate(cols)]
    header = '  ' + '  '.join(str(c).ljust(w) for c, w in zip(cols, col_widths))
    print(header)
    print('  ' + '  '.join('-' * w for w in col_widths))
    for row in rows:
        print('  ' + '  '.join(str(v if v is not None else '–').ljust(w)
                                for v, w in zip(row, col_widths)))


# ── main loop ─────────────────────────────────────────────────────────────────

def render(cur, iteration, elapsed_total):
    clear()
    now = time.strftime('%H:%M:%S')
    print(f'\033[1mAurora Progress Monitor\033[0m  —  {HOST[:50]}')
    print(f'Refresh #{iteration}  |  {now}  |  total watch time: {fmt_secs(elapsed_total)}  |  interval: {REFRESH_INTERVAL}s')

    # ── active queries ────────────────────────────────────────────────────────
    section('Active queries')
    rows, cols = fetch(cur, Q_ACTIVITY)
    if not rows:
        print('  (no active queries)')
    else:
        for r in rows:
            pid, user, state, wet, we, secs, snippet = r
            wait = f'{wet}/{we}' if wet else 'running'
            print(f'  pid={pid} user={user} state={state} wait={wait} elapsed={fmt_secs(secs)}')
            print(f'    {snippet}')

    # ── index creation progress ───────────────────────────────────────────────
    section('CREATE INDEX progress')
    rows, _ = fetch(cur, Q_INDEX_PROGRESS)
    if not rows:
        print('  (no index build in progress)')
    else:
        for r in rows:
            schema, tbl, idx, phase, bd, bt, pct_b, td, tt, pct_t = r
            print(f'  {schema}.{idx}')
            print(f'    phase : {phase}')
            print(f'    blocks: {bar(pct_b)}  ({bd or 0}/{bt or "?"})')
            print(f'    tuples: {bar(pct_t)}  ({td or 0}/{tt or "?"})')

    # ── analyze progress ──────────────────────────────────────────────────────
    rows, _ = fetch(cur, Q_ANALYZE_PROGRESS)
    if rows:
        section('ANALYZE progress')
        for r in rows:
            schema, tbl, phase, scanned, total, pct = r
            print(f'  {schema}.{tbl}  phase={phase}  {bar(pct)}  ({scanned or 0}/{total or "?"})')

    # ── vacuum progress ───────────────────────────────────────────────────────
    rows, _ = fetch(cur, Q_VACUUM_PROGRESS)
    if rows:
        section('VACUUM progress')
        for r in rows:
            schema, tbl, phase, scanned, total, pct = r
            print(f'  {schema}.{tbl}  phase={phase}  {bar(pct)}  ({scanned or 0}/{total or "?"})')

    # ── table sizes ───────────────────────────────────────────────────────────
    section('Table row counts & sizes')
    rows, _ = fetch(cur, Q_TABLE_SIZES, (list(SCHEMAS),))
    if not rows:
        print('  (tables not yet created, or no access)')
    else:
        prev_schema = None
        for schema, tbl, live_rows, tbl_size, total_size in rows:
            if schema != prev_schema:
                print(f'\n  \033[1m{schema}\033[0m')
                prev_schema = schema
            row_str = f'{live_rows:>12,}' if live_rows is not None else '           –'
            print(f'    {tbl:<30}  rows={row_str}  data={tbl_size:<10}  total={total_size}')

    # ── blocking locks ────────────────────────────────────────────────────────
    rows, _ = fetch(cur, Q_LOCKS)
    if rows:
        section('\033[1;31mBlocking locks\033[0m')
        for r in rows:
            wpid, wuser, wq, bpid, buser, bq = r
            print(f'  WAITING  pid={wpid} ({wuser}): {wq}')
            print(f'  BLOCKED BY pid={bpid} ({buser}): {bq}')

    print(f'\n\033[2m(Press Ctrl+C to stop)\033[0m')


def main():
    print('Connecting to Aurora...')
    try:
        conn = connect()
    except Exception as e:
        print(f'Connection failed: {e}')
        sys.exit(1)

    conn.autocommit = True
    print(f'Connected. Watching every {REFRESH_INTERVAL}s — Ctrl+C to stop.\n')
    time.sleep(1)

    iteration = 0
    start = time.time()
    token_refresh_at = start + 12 * 60  # IAM token valid 15 min; refresh at 12

    try:
        with conn.cursor() as cur:
            while True:
                # Refresh IAM token before it expires (15 min TTL)
                if time.time() >= token_refresh_at:
                    try:
                        conn.close()
                        conn = connect()
                        conn.autocommit = True
                        cur = conn.cursor()
                        token_refresh_at = time.time() + 12 * 60
                    except Exception:
                        pass

                iteration += 1
                try:
                    render(cur, iteration, time.time() - start)
                except Exception as e:
                    clear()
                    print(f'Render error: {e}')

                time.sleep(REFRESH_INTERVAL)

    except KeyboardInterrupt:
        print('\nStopped.')
    finally:
        conn.close()


if __name__ == '__main__':
    main()
