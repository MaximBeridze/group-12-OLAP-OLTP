import sys
import os
import boto3
import psycopg2
import subprocess

AURORA_HOST = 'database-rdbms-for-production.cluster-c9wi2004k50i.eu-west-3.rds.amazonaws.com'
AURORA_PORT = 5432
AURORA_DB   = 'postgres'
REGION      = 'eu-west-3'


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
    if len(sys.argv) != 4:
        print("Usage: python run_all.py <user> <aws_key> <aws_secret>")
        sys.exit(1)

    user = sys.argv[1]
    access_key = sys.argv[2]
    secret_key = sys.argv[3]

    token = get_token(user, access_key, secret_key)

    print("Starting migration...")

    run_sql_file_psql(user, token, "group_12_oltp.sql")
    run_sql_file_psql(user, token, "group_12_olap.sql")

    print("\nALL DONE SUCCESSFULLY")