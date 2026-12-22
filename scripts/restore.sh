#!/bin/bash

# =============================================================================
# Restore helper. Two stages, in this order, on a rebuilt server:
#
#   1. BEFORE setup.sh:
#        sudo bash restore.sh files /path/to/files_YYYY-MM-DD_HHMMSS.tar.gz
#      Copies website/app data back into /opt/deploy/data and restores the secret
#      config files (.env, sftp.json, notify.env) so setup.sh reuses the old passwords.
#
#   2. AFTER setup.sh has started the containers:
#        sudo bash restore.sh databases /path/to/postgres_full_*.sql.gz /path/to/mariadb_full_*.sql.gz
#      Stops the app containers, drops their databases, loads the dumps, then starts the apps.
#      This REPLACES the current database contents.
# =============================================================================

set -euo pipefail

DEPLOY_ROOT="${DEPLOY_ROOT:-/opt/deploy}"
STAGE=""
APP_CONTAINERS=(n8n-automation activepieces-automation huginn-automation php-webserver)

usage() {
    echo "Usage:"
    echo "  sudo bash $0 files <files_archive.tar.gz>                          (run before setup.sh)"
    echo "  sudo bash $0 databases <postgres_dump.sql.gz> <mariadb_dump.sql.gz> (run after setup.sh)"
    exit 1
}

confirm() {
    echo "$1"
    read -r -p "Type RESTORE to continue: " answer
    if [ "$answer" != "RESTORE" ]; then
        echo "Cancelled. Nothing was changed."
        exit 1
    fi
}

restore_files() {
    local archive="$1"
    [ -f "$archive" ] || { echo "Archive not found: $archive"; exit 1; }

    confirm "This copies the archive's data into $DEPLOY_ROOT/data and replaces matching secret files in $DEPLOY_ROOT."

    STAGE=$(mktemp -d)
    trap 'rm -rf "$STAGE"' EXIT
    tar -xzf "$archive" -C "$STAGE"

    if [ ! -d "$STAGE/secrets" ]; then
        echo "This archive has no secrets/ folder. It was made before secrets were added to backups."
        echo "Secret files were NOT restored. Copy them by hand before running setup.sh."
    fi

    # Website and app data: everything except the secrets/ folder.
    mkdir -p "$DEPLOY_ROOT/data"
    find "$STAGE" -mindepth 1 -maxdepth 1 ! -name secrets -exec cp -a {} "$DEPLOY_ROOT/data/" \;

    # Secret files: each goes back to its original path with mode 600.
    if [ -d "$STAGE/secrets" ]; then
        local rel
        while IFS= read -r rel; do
            rel="${rel#./}"
            mkdir -p "$DEPLOY_ROOT/$(dirname "$rel")"
            install -m 600 "$STAGE/secrets/$rel" "$DEPLOY_ROOT/$rel"
            echo "Restored $DEPLOY_ROOT/$rel"
        done < <(cd "$STAGE/secrets" && find . -type f)
    fi

    echo ""
    echo "Files restored. Next: run setup.sh, then restore the databases."
}

restore_databases() {
    local pg_dump="$1" maria_dump="$2"
    [ -f "$pg_dump" ] || { echo "PostgreSQL dump not found: $pg_dump"; exit 1; }
    [ -f "$maria_dump" ] || { echo "MariaDB dump not found: $maria_dump"; exit 1; }

    confirm "This REPLACES the current PostgreSQL and MariaDB data with the dumps. The app containers are stopped during the restore."

    echo "Stopping app containers..."
    local c
    for c in "${APP_CONTAINERS[@]}"; do
        docker stop "$c" > /dev/null 2>&1 || true
    done

    echo "Dropping the application databases so the dump loads into empty ones..."
    docker exec -i postgres-db sh -c 'export PGPASSWORD="$POSTGRES_PASSWORD"; psql -v ON_ERROR_STOP=1 -U admin -d postgres' <<'SQL'
DROP DATABASE IF EXISTS n8n;
DROP DATABASE IF EXISTS activepieces;
DROP DATABASE IF EXISTS huginn;
SQL
    docker exec -i mariadb-db sh -c 'export MYSQL_PWD="$MARIADB_ROOT_PASSWORD"; mariadb -u root' <<'SQL'
DROP DATABASE IF EXISTS web_app_db;
SQL

    echo "Restoring PostgreSQL..."
    gunzip -c "$pg_dump" | docker exec -i postgres-db sh -c 'export PGPASSWORD="$POSTGRES_PASSWORD"; psql -U admin -d postgres'

    echo "Restoring MariaDB..."
    gunzip -c "$maria_dump" | docker exec -i mariadb-db sh -c 'export MYSQL_PWD="$MARIADB_ROOT_PASSWORD"; mariadb -u root'

    echo "Starting app containers..."
    for c in "${APP_CONTAINERS[@]}"; do
        docker start "$c" > /dev/null 2>&1 || echo "Could not start $c. Check: sudo docker logs $c"
    done

    echo ""
    echo "Databases restored. Check that every service answers, e.g. with the smoke test:"
    echo "  sudo $DEPLOY_ROOT/scripts/smoke_test.sh <your-domain> https 2"
}

main() {
    if [ "$EUID" -ne 0 ]; then
        echo "Run this script with sudo." >&2
        exit 1
    fi

    case "${1:-}" in
        files)
            [ $# -eq 2 ] || usage
            restore_files "$2"
            ;;
        databases)
            [ $# -eq 3 ] || usage
            restore_databases "$2" "$3"
            ;;
        *)
            usage
            ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
