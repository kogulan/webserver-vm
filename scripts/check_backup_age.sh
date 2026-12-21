#!/bin/bash

# =============================================================================
# Backup age check
#   Alerts through Telegram when:
#     - no backup has been recorded yet,
#     - the most recent backup failed, or
#     - the last successful backup is older than MAX_AGE_DAYS.
#   Runs daily from cron (added by setup.sh). Prints OK and sends nothing when all is well.
# =============================================================================

DEPLOY_ROOT="${DEPLOY_ROOT:-/opt/deploy}"
BACKUP_DIR="${BACKUP_DIR:-$DEPLOY_ROOT/backups}"
NOTIFY_ENV="${NOTIFY_ENV:-$DEPLOY_ROOT/scripts/notify.env}"
MAX_AGE_DAYS="${MAX_AGE_DAYS:-8}"
STATUS_FILE="$BACKUP_DIR/last_backup_status"
LAST_OK_FILE="$BACKUP_DIR/last_success_epoch"
HOST_LABEL="$(hostname)"

get_value() {
    local key="$1" file="$2"
    [ -f "$file" ] || return 0
    grep "^${key}=" "$file" | head -n 1 | cut -d'=' -f2- | tr -d '\r' || true
}

send_telegram() {
    local message="$1" token chat
    token=$(get_value TELEGRAM_BOT_TOKEN "$NOTIFY_ENV")
    chat=$(get_value TELEGRAM_CHAT_ID "$NOTIFY_ENV")
    if [ -z "$token" ] || [ -z "$chat" ]; then
        echo "Telegram not configured in $NOTIFY_ENV; skipping alert."
        return 0
    fi
    # Settings go through stdin so the bot token does not appear in the process list.
    if ! curl -fsS -m 15 -K - >/dev/null 2>&1 <<EOF
url = "https://api.telegram.org/bot${token}/sendMessage"
data-urlencode = "chat_id=${chat}"
data-urlencode = "text=${message}"
EOF
    then
        echo "Telegram alert could not be sent."
    fi
    return 0
}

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
