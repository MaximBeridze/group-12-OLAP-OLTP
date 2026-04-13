import argparse
import os
import boto3
import psycopg2

AURORA_HOST = 'database-rdbms-for-production.cluster-c9wi2004k50i.eu-west-3.rds.amazonaws.com'
AURORA_PORT = 5432
AURORA_DB = 'postgres'
REGION = 'eu-west-3'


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


def get_iam_token(user: str, access_key: str, secret_key: str) -> str:
    session = boto3.Session(
        aws_access_key_id=access_key,
        aws_secret_access_key=secret_key,
        region_name=REGION,
    )
    client = session.client('rds')
    return client.generate_db_auth_token(
        DBHostname=AURORA_HOST,
        Port=AURORA_PORT,
        DBUsername=user,
        Region=REGION,
    )


def connect(user: str, password: str, host: str, port: int, dbname: str):
    conn = psycopg2.connect(
        host=host,
        port=port,
        dbname=dbname,
        user=user,
        password=password,
        sslmode='require',
        options='-c client_encoding=UTF8',
    )
    conn.autocommit = True
    return conn


def run_query(conn, query: str):
    with conn.cursor() as cur:
        cur.execute(query)
        try:
            return cur.fetchall()
        except psycopg2.ProgrammingError:
            return []


def run_default_checks(conn):
    checks = {
        'stg_title_basics count': 'SELECT COUNT(*) FROM public.stg_title_basics;',
        'OLTP titles count': 'SELECT COUNT(*) FROM group_12_oltp.titles;',
        'OLTP people count': 'SELECT COUNT(*) FROM group_12_oltp.people;',
        'OLTP ratings count': 'SELECT COUNT(*) FROM group_12_oltp.ratings;',
        'OLTP title_display count': 'SELECT COUNT(*) FROM group_12_oltp.title_display;',
        'OLAP fact_title count': 'SELECT COUNT(*) FROM group_12_olap.fact_title;',
        'OLAP dim_person count': 'SELECT COUNT(*) FROM group_12_olap.dim_person;',
        'OLAP dim_genre count': 'SELECT COUNT(*) FROM group_12_olap.dim_genre;',
        'OLAP dim_time count': 'SELECT COUNT(*) FROM group_12_olap.dim_time;',
        'stg_title_basics sample': 'SELECT tconst, titleType FROM public.stg_title_basics LIMIT 3;',
        'OLTP titles sample': 'SELECT tconst, title_type FROM group_12_oltp.titles LIMIT 3;',
        'OLAP fact_title sample': 'SELECT tconst, title_type_key FROM group_12_olap.fact_title LIMIT 3;',
    }
    print('Running default query checks:')
    for name, sql in checks.items():
        try:
            rows = run_query(conn, sql)
            if 'sample' in name:
                value = f"{len(rows)} rows"
                if rows:
                    print(f'  {name}: {value}')
                    for row in rows[:3]:  # Show first 3 rows
                        print(f'    {row}')
                else:
                    print(f'  {name}: 0 rows')
            else:
                value = rows[0][0] if rows else 'OK'
                print(f'  {name}: {value}')
        except Exception as exc:
            print(f'  {name}: ERROR - {exc}')


def test_olap_insert(conn):
    print('\nTesting INSERT into OLAP fact_title...')
    try:
        # First check if table is empty
        count_before = run_query(conn, 'SELECT COUNT(*) FROM group_12_olap.fact_title;')[0][0]
        print(f'  Count before: {count_before}')

        # Try a small insert
        sql = """
        INSERT INTO group_12_olap.fact_title (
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
            0,
            0
        FROM public.stg_title_basics tb
        LEFT JOIN group_12_olap.dim_title_type dtt
            ON dtt.title_type = tb.titleType
        LEFT JOIN group_12_olap.dim_time dt
            ON dt.year = tb.startYear
        LEFT JOIN public.stg_title_ratings tr
            ON tr.tconst = tb.tconst
        WHERE tb.tconst IS NOT NULL
        LIMIT 10;
        """
        run_query(conn, sql)  # This will commit since autocommit=True

        count_after = run_query(conn, 'SELECT COUNT(*) FROM group_12_olap.fact_title;')[0][0]
        print(f'  Count after: {count_after}')
        print(f'  Rows inserted: {count_after - count_before}')

        if count_after > count_before:
            print('  ✅ Test OLAP insert successful!')
        else:
            print('  ❌ Test OLAP insert failed - no rows inserted')

    except Exception as exc:
        print(f'  ❌ Test OLAP insert error: {exc}')


def main():
    parser = argparse.ArgumentParser(description='Run query checks against the Postgres DB.')
    parser.add_argument('--env-file', default='.env', help='Path to a .env file with credentials')
    parser.add_argument('--host', default=AURORA_HOST, help='Database host')
    parser.add_argument('--port', default=AURORA_PORT, type=int, help='Database port')
    parser.add_argument('--dbname', default=AURORA_DB, help='Database name')
    parser.add_argument('--user', help='Database user name')
    parser.add_argument('--aws-key', help='AWS access key ID')
    parser.add_argument('--aws-secret', help='AWS secret access key')
    parser.add_argument('--query', help='Optional SQL query to run after the default checks')
    args = parser.parse_args()

    if args.env_file:
        load_env_file(args.env_file)

    user = args.user or os.environ.get('DB_USER')
    aws_key = args.aws_key or os.environ.get('AWS_ACCESS_KEY_ID')
    aws_secret = args.aws_secret or os.environ.get('AWS_SECRET_ACCESS_KEY')

    if not user or not aws_key or not aws_secret:
        raise SystemExit(
            'Missing credentials. Provide --user, --aws-key, --aws-secret, or set DB_USER, AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY in the environment or .env file.'
        )

    token = get_iam_token(user, aws_key, aws_secret)

    print(f'Connecting to {args.host}:{args.port}/{args.dbname} as {user}...')
    conn = connect(user, token, args.host, args.port, args.dbname)

    try:
        run_default_checks(conn)

        test_olap_insert(conn)

        if args.query:
            print(f'\nRunning custom query: {args.query}')
            rows = run_query(conn, args.query)
            if rows:
                for row in rows:
                    print('  ' + '\t'.join(str(col) for col in row))
            else:
                print('  Query completed successfully (no result rows).')
    finally:
        conn.close()


if __name__ == '__main__':
    main()
