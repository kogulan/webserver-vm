#!/bin/bash

# =============================================================================
# OCI One-Click Update & Upgrade Script
#   1. Backup. This is a hard gate: if it fails, nothing else runs.
#   2. Update OS packages.
#   3. Pull and restart each stack using the exact versions in versions.env.
#   4. Check that every container is running and not restarting.
# A Telegram message is sent whenever a step fails.
#
# Options:
#   --skip-backup   Run the update without a backup. Only use this deliberately.
# =============================================================================

set -eEo pipefail

DEPLOY_ROOT="${DEPLOY_ROOT:-/opt/deploy}"
BACKUP_DIR="$DEPLOY_ROOT/backups"
NOTIFY_ENV="$DEPLOY_ROOT/scripts/notify.env"
HOST_LABEL="$(hostname)"
SKIP_BACKUP=0

SERVICES=(db automation webserver storage proxy)
CONTAINERS=(
    postgres-db mariadb-db adminer redis
    n8n-automation activepieces-automation huginn-automation
    php-webserver sftp-server nginx-proxy
)

# Colors (defined here so they exist even if utils.sh is missing)
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

declare -A RESTARTS_BEFORE=()

# -----------------------------------------------------------------------------
# Load shared helpers (decision #19: fail before changing anything if missing)
# -----------------------------------------------------------------------------
UTILS="$DEPLOY_ROOT/scripts/utils.sh"
if [ ! -f "$UTILS" ]; then
    echo -e "${RED}ERROR: $UTILS not found. Nothing was changed.${NC}" >&2
    echo "Re-run setup.sh to restore the scripts, then try again." >&2
    exit 1
fi
source "$UTILS"

# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------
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

fail() {
    local step="$1"
    echo -e "${RED}UPDATE FAILED: $step${NC}"
    send_telegram "❌ Update FAILED on $HOST_LABEL at $(date '+%Y-%m-%d %H:%M'): $step"
    exit 1
}

# Same as setup.sh: versions.env for image tags, the folder's .env for passwords.
compose() {
    local args=(--env-file "$DEPLOY_ROOT/versions.env")
    [ -f "$PWD/.env" ] && args+=(--env-file "$PWD/.env")
    docker compose "${args[@]}" "$@"
}

restart_count() {
    docker inspect -f '{{.RestartCount}}' "$1" 2>/dev/null || echo "missing"
}

# -----------------------------------------------------------------------------
# Steps
# -----------------------------------------------------------------------------
run_backup_gate() {
    if [ "$SKIP_BACKUP" -eq 1 ]; then
        echo -e "${RED}WARNING: --skip-backup given. Continuing WITHOUT a backup.${NC}"
        return 0
    fi
    if [ ! -f "$DEPLOY_ROOT/scripts/backup.sh" ]; then
        fail "backup script missing at $DEPLOY_ROOT/scripts/backup.sh. Update stopped before any change."
    fi
    if ! bash "$DEPLOY_ROOT/scripts/backup.sh"; then
        fail "backup failed. Update stopped before any change."
    fi
    if ! grep -q '^result=success' "$BACKUP_DIR/last_backup_status" 2>/dev/null; then
        fail "backup status does not show success. Update stopped before any change."
    fi
    echo -e "${GREEN}Backup verified.${NC}"
}

update_stacks() {
    local svc dir
    for svc in "${SERVICES[@]}"; do
        dir="$DEPLOY_ROOT/$svc"
        [ -d "$dir" ] || continue
        echo "Updating $svc..."
        cd "$dir"

        if [ "$svc" == "db" ]; then
            migrate_postgres "$DEPLOY_ROOT"
        fi

        compose pull --ignore-buildable || fail "pulling images for $svc"
        compose up -d --build || fail "starting $svc"
    done
}

check_containers() {
    # Give containers time to start or crash before checking.
    sleep 60
    local c state now
    for c in "${CONTAINERS[@]}"; do
        state=$(docker inspect -f '{{.State.Status}}' "$c" 2>/dev/null || echo "missing")
        if [ "$state" != "running" ]; then
            fail "container $c is $state after the update"
        fi
        now=$(restart_count "$c")
        if [ "$now" != "${RESTARTS_BEFORE[$c]:-}" ]; then
            fail "container $c restarted during the update (possible crash loop)"
        fi
    done
    echo -e "${GREEN}All containers are running.${NC}"
}

# -----------------------------------------------------------------------------
# Main
# -----------------------------------------------------------------------------
main() {
    if [ "$EUID" -ne 0 ]; then
        echo "Run this script with sudo." >&2
        exit 1
    fi

    for arg in "$@"; do
        case "$arg" in
            --skip-backup) SKIP_BACKUP=1 ;;
            *) echo "Unknown option: $arg" >&2; exit 1 ;;
        esac
    done

    trap 'fail "unexpected error (line $LINENO)"' ERR

    echo -e "${GREEN}Starting full system update...${NC}"

    echo -e "${YELLOW}[1/5] Backup (required before updating)...${NC}"
    run_backup_gate

    echo -e "${YELLOW}[2/5] Updating OS packages...${NC}"
    DEBIAN_FRONTEND=noninteractive apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get upgrade -y

    # Record restart counts before anything is restarted.
    local c
    for c in "${CONTAINERS[@]}"; do
        RESTARTS_BEFORE[$c]=$(restart_count "$c")
    done

    echo -e "${YELLOW}[3/5] Updating Docker containers...${NC}"
    update_stacks

    echo -e "${YELLOW}[4/5] Checking containers...${NC}"
    check_containers

    echo -e "${YELLOW}[5/5] Cleaning up old Docker images...${NC}"
    docker image prune -f

    echo -e "${GREEN}================================================================${NC}"
    echo -e "${GREEN}Update Completed Successfully!${NC}"
    echo -e "${GREEN}================================================================${NC}"

    if [ -f /var/run/reboot-required ]; then
        echo -e "${RED}NOTE: A system reboot is required to complete some OS updates.${NC}"
        echo -e "You can reboot by typing: ${YELLOW}sudo reboot${NC}"
    else
        echo -e "No system reboot is required."
    fi
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
