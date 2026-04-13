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
    )
    conn.autocommit = True
    return conn


def list_tables(conn):
    query = """
    SELECT table_schema, table_name
    FROM information_schema.tables
    WHERE table_schema IN ('public', 'group_12_oltp', 'group_12_olap')
      AND table_type = 'BASE TABLE'
    ORDER BY table_schema, table_name;
    """
    with conn.cursor() as cur:
        cur.execute(query)
        rows = cur.fetchall()
    return rows


def list_staging(conn):
    query = """
    SELECT table_name
    FROM information_schema.tables
    WHERE table_schema = 'public'
      AND table_name LIKE 'stg_%'
    ORDER BY table_name;
    """
    with conn.cursor() as cur:
        cur.execute(query)
        rows = cur.fetchall()
    return [row[0] for row in rows]


def main():
    parser = argparse.ArgumentParser(description='Check Postgres DB schemas and staging tables.')
    parser.add_argument('--env-file', default='.env', help='Path to a .env file with credentials')
    parser.add_argument('--host', default=AURORA_HOST, help='Database host')
    parser.add_argument('--port', default=AURORA_PORT, type=int, help='Database port')
    parser.add_argument('--dbname', default=AURORA_DB, help='Database name')
    parser.add_argument('--user', help='Database user name')
    parser.add_argument('--aws-key', help='AWS access key ID')
    parser.add_argument('--aws-secret', help='AWS secret access key')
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

    print('Generating IAM auth token...')
    token = get_iam_token(user, aws_key, aws_secret)

    print(f'Connecting to {args.host}:{args.port}/{args.dbname} as {user}...')
    conn = connect(user, token, args.host, args.port, args.dbname)

    try:
        print('\nSchemas and tables in public/group_12_oltp/group_12_olap:')
        rows = list_tables(conn)
        if rows:
            for schema, table in rows:
                print(f'  {schema}.{table}')
        else:
            print('  No tables found in those schemas.')

        print('\nStaging tables in public:')
        staging = list_staging(conn)
        if staging:
            for table in staging:
                print(f'  public.{table}')
        else:
            print('  No stg_* tables found in public.')

    finally:
        conn.close()


if __name__ == '__main__':
    main()
