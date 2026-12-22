#!/bin/bash

# =============================================================================
# Backup script
#   - Dumps all PostgreSQL and MariaDB databases
#   - Archives the data folder plus the secret config files (stored under secrets/)
#   - Writes a status file on every run, and records the time of each success
#   - Sends a Telegram message on success and on failure (if notify.env is set up)
# =============================================================================

set -eEo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

DEPLOY_ROOT="${DEPLOY_ROOT:-/opt/deploy}"
BACKUP_DIR="${BACKUP_DIR:-$DEPLOY_ROOT/backups}"
DATA_DIR="${DATA_DIR:-$DEPLOY_ROOT/data}"
export NOTIFY_ENV="${NOTIFY_ENV:-$DEPLOY_ROOT/scripts/notify.env}"
STATUS_FILE="$BACKUP_DIR/last_backup_status"
DATE=$(date +%Y-%m-%d_%H%M%S)
RETENTION_DAYS="${RETENTION_DAYS:-7}"
HOST_LABEL="$(hostname)"
STAGE=""

# Shared helpers: get_value and send_telegram
# shellcheck disable=SC1091  # path is computed at runtime
source "$SCRIPT_DIR/utils.sh"

# Secret files included in the files archive, stored under secrets/ with the same relative path.
SECRET_FILES=(
    ".env"
    "db/.env"
    "automation/.env"
    "webserver/.env"
    "storage/sftp.json"
    "scripts/notify.env"
)

write_status() {
    local result="$1" detail="$2"
    mkdir -p "$BACKUP_DIR"
    printf 'result=%s\ntime=%s\ndetail=%s\n' "$result" "$(date '+%Y-%m-%d %H:%M:%S')" "$detail" > "$STATUS_FILE"
    chmod 600 "$STATUS_FILE"
}

fail() {
    local step="$1"
    echo "Backup failed: $step"
    write_status "failed" "$step"
    send_telegram "❌ Backup FAILED on $HOST_LABEL at $(date '+%Y-%m-%d %H:%M'): $step"
    exit 1
}

main() {
    umask 077
    trap 'fail "unexpected error (line $LINENO)"' ERR
    trap 'rm -rf "$STAGE"' EXIT

    echo "Starting backup at $(date)"
    mkdir -p "$BACKUP_DIR"

    echo "Backing up PostgreSQL..."
    if ! docker exec postgres-db sh -c 'export PGPASSWORD="$POSTGRES_PASSWORD"; pg_dumpall -U admin' | gzip > "$BACKUP_DIR/postgres_full_$DATE.sql.gz"; then
        fail "PostgreSQL dump"
    fi

    echo "Backing up MariaDB..."
    if ! docker exec mariadb-db sh -c 'export MYSQL_PWD="$MARIADB_ROOT_PASSWORD"; mariadb-dump -u root --all-databases' | gzip > "$BACKUP_DIR/mariadb_full_$DATE.sql.gz"; then
        fail "MariaDB dump"
    fi

    echo "Staging secret files..."
    STAGE=$(mktemp -d)
    mkdir -p "$STAGE/secrets"
    local f
    for f in "${SECRET_FILES[@]}"; do
        if [ -f "$DEPLOY_ROOT/$f" ]; then
            mkdir -p "$STAGE/secrets/$(dirname "$f")"
            install -m 600 "$DEPLOY_ROOT/$f" "$STAGE/secrets/$f"
        fi
    done

    echo "Backing up files..."
    local archive="$BACKUP_DIR/files_$DATE.tar.gz"
    # Excludes are anchored to the top of data/, so only the two database folders are skipped.
    if ! tar -czf "$archive" \
            --anchored --exclude=./postgres --exclude=./mariadb \
            -C "$DATA_DIR" . \
            -C "$STAGE" secrets; then
        fail "files archive"
    fi
    chmod 600 "$archive"

    echo "Cleaning up backups older than $RETENTION_DAYS days..."
    find "$BACKUP_DIR" -type f -mtime +"$RETENTION_DAYS" -delete

    local summary="" item
    for item in "$BACKUP_DIR/postgres_full_$DATE.sql.gz" "$BACKUP_DIR/mariadb_full_$DATE.sql.gz" "$archive"; do
        summary+="$(basename "$item") $(du -h "$item" | cut -f1); "
    done

    write_status "success" "$summary"
    date +%s > "$BACKUP_DIR/last_success_epoch"
    echo "Backup completed successfully at $(date)"
    send_telegram "✅ Backup OK on $HOST_LABEL at $(date '+%Y-%m-%d %H:%M'). $summary"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
