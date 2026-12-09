#!/bin/sh
set -e

# `docker run --env-file` keeps quotes literally (KEY="value" -> "value" with
# the quotes), unlike django-environ when it reads .env. Strip one pair of
# matching surrounding quotes from every variable, then re-run this script.
if [ -z "${_NCV_ENV_UNQUOTED:-}" ]; then
    export _NCV_ENV_UNQUOTED=1
    exec python -c '
import os, sys
env = {}
for k, v in os.environ.items():
    if len(v) >= 2 and v[0] == v[-1] and v[0] in "\"'"'"'":
        v = v[1:-1]
    env[k] = v
os.execvpe(sys.argv[1], sys.argv[1:], env)
' "$0" "$@"
fi

# Fail fast with a clear message when a required env var is missing.
required="SECRET_KEY ALLOWED_HOSTS OIDC_RP_CLIENT_ID OIDC_RP_CLIENT_SECRET \
SERVICE_ACCOUNT_URL SERVICE_ACCOUNT_APPKEY SERVICE_ACCOUNT_FILEPATH_PLACEHOLDER"

# "dev" (default) uses SQLite, any other value Postgres (see settings.py).
if [ "${ENVIRONMENT:-dev}" = "dev" ]; then
    # Default SQLite file lives in the data volume (SQLITE_PATH set in the Dockerfile).
    export SQLITE_PATH="${SQLITE_PATH:-${DATA_DIR:-/app/data}/db.sqlite3}"
    mkdir -p "$(dirname "$SQLITE_PATH")"
else
    required="$required DATABASE_NAME"
fi

missing=""
for var in $required; do
    eval "val=\${$var:-}"
    [ -z "$val" ] && missing="$missing $var"
done

if [ -n "$missing" ]; then
    echo "ERROR: missing required environment variables:$missing" >&2
    echo "Pass them with --env-file .env or -e VAR=value (see .env.example)." >&2
    exit 1
fi

mkdir -p "$MEDIA_ROOT" "$LOG_ROOT_PATH"
# WhiteNoise warns at every worker start if STATIC_ROOT does not exist.
[ -n "${STATIC_ROOT:-}" ] && mkdir -p "$STATIC_ROOT"

# Retry migrations so the container survives a database that is still starting.
tries="${DB_WAIT_RETRIES:-30}"
until python manage.py migrate --noinput; do
    tries=$((tries - 1))
    if [ "$tries" -le 0 ]; then
        echo "ERROR: database not reachable, giving up." >&2
        exit 1
    fi
    echo "Database not ready, retrying in 2s ($tries attempts left)..." >&2
    sleep 2
done

exec "$@"
