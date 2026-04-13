import sys
import os
import boto3
import psycopg2
import subprocess

AURORA_HOST = 'database-rdbms-for-production.cluster-c9wi2004k50i.eu-west-3.rds.amazonaws.com'
AURORA_PORT = 5432
AURORA_DB   = 'postgres'
REGION      = 'eu-west-3'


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


def get_token(user, access_key, secret_key):
    session = boto3.Session(
        aws_access_key_id=access_key,
        aws_secret_access_key=secret_key,
        region_name=REGION
    )

    return session.client('rds').generate_db_auth_token(
        DBHostname=AURORA_HOST,
        Port=AURORA_PORT,
        DBUsername=user,
        Region=REGION
    )


def run_sql_file_psql(user, password, file):
    print(f"\nRunning {file} with psql...")

    env = os.environ.copy()

    # IMPORTANT: correct psql environment variables
    env["PGHOST"] = "database-rdbms-for-production.cluster-c9wi2004k50i.eu-west-3.rds.amazonaws.com"
    env["PGPORT"] = "5432"
    env["PGDATABASE"] = "postgres"
    env["PGUSER"] = user
    env["PGPASSWORD"] = password
    env["PGSSLMODE"] = "require"
    env["PGCLIENTENCODING"] = "UTF8"

    cmd = [
        "psql",
        "-f",
        file
    ]

    result = subprocess.run(cmd, env=env, capture_output=True, text=True)

    if result.returncode != 0:
        print("\n❌ ERROR:")
        print(result.stderr)
        raise Exception("psql execution failed")

    print(f"{file} completed successfully.")

if __name__ == "__main__":
    load_env_file()

    if len(sys.argv) == 4:
        user = sys.argv[1]
        access_key = sys.argv[2]
        secret_key = sys.argv[3]
    else:
        user = os.environ.get('DB_USER')
        access_key = os.environ.get('AWS_ACCESS_KEY_ID')
        secret_key = os.environ.get('AWS_SECRET_ACCESS_KEY')

    if not user or not access_key or not secret_key:
        print("Usage: python run_all.py <user> <aws_key> <aws_secret>")
        print("Or set DB_USER, AWS_ACCESS_KEY_ID, and AWS_SECRET_ACCESS_KEY in .env or the environment.")
        sys.exit(1)

    token = get_token(user, access_key, secret_key)

    print("Starting migration...")

    run_sql_file_psql(user, token, "group_12_oltp.sql")
    run_sql_file_psql(user, token, "group_12_olap.sql")

    print("\nALL DONE SUCCESSFULLY")