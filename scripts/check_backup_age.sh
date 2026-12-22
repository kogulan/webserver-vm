#!/bin/bash

# =============================================================================
# Backup age check
#   Alerts through Telegram when:
#     - no backup has been recorded yet,
#     - the most recent backup failed, or
#     - the last successful backup is older than MAX_AGE_DAYS.
#   Runs daily from cron (added by setup.sh). Prints OK and sends nothing when all is well.
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

DEPLOY_ROOT="${DEPLOY_ROOT:-/opt/deploy}"
BACKUP_DIR="${BACKUP_DIR:-$DEPLOY_ROOT/backups}"
export NOTIFY_ENV="${NOTIFY_ENV:-$DEPLOY_ROOT/scripts/notify.env}"
MAX_AGE_DAYS="${MAX_AGE_DAYS:-8}"
STATUS_FILE="$BACKUP_DIR/last_backup_status"
LAST_OK_FILE="$BACKUP_DIR/last_success_epoch"
HOST_LABEL="$(hostname)"

# Shared helpers: get_value and send_telegram
# shellcheck disable=SC1091  # path is computed at runtime
source "$SCRIPT_DIR/utils.sh"

main() {
    local now problem="" last_result detail last_ok age_days=""
    now=$(date +%s)

    if [ ! -f "$STATUS_FILE" ]; then
        problem="no backup has been recorded yet"
    else
        last_result=$(get_value result "$STATUS_FILE")
        detail=$(get_value detail "$STATUS_FILE")
        if [ "$last_result" != "success" ]; then
            problem="the most recent backup failed ($detail)"
        fi
    fi

    if [ -z "$problem" ]; then
        if [ ! -f "$LAST_OK_FILE" ]; then
            problem="no successful backup is recorded"
        else
            last_ok=$(cat "$LAST_OK_FILE")
            age_days=$(( (now - last_ok) / 86400 ))
            if [ "$age_days" -ge "$MAX_AGE_DAYS" ]; then
                problem="the last successful backup was $age_days days ago"
            fi
        fi
    fi

    if [ -n "$problem" ]; then
        echo "BACKUP CHECK: $problem"
        send_telegram "⚠️ Backup check on $HOST_LABEL: $problem"
        return 1
    fi

    echo "Backup check OK: last successful backup $age_days days ago."
    return 0
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
