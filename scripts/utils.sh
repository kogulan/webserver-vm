#!/bin/bash

# Shared utility functions for OCI Deployment scripts

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

sanitize_domain() {
    local domain="$1"
    # Remove protocol (http:// or https://)
    domain=$(echo "$domain" | sed -E 's|^https?://||i')
    # Remove trailing slash
    domain="${domain%/}"
    echo "$domain"
}

# -----------------------------------------------------------------------------
# Config file and Telegram helpers (single copy, used by backup, update, and checks)
# -----------------------------------------------------------------------------

get_value() {
    # get_value KEY FILE: prints the value of KEY=value in FILE. Prints nothing if missing.
    local key="$1" file="$2"
    [ -f "$file" ] || return 0
    grep "^${key}=" "$file" | head -n 1 | cut -d'=' -f2- | tr -d '\r' || true
}

send_telegram() {
    # send_telegram MESSAGE
    # Uses TELEGRAM_BOT_TOKEN and TELEGRAM_CHAT_ID from $NOTIFY_ENV. Skips quietly if not set.
    # The token is passed through stdin so it does not appear in the process list.
    local message="$1" token chat
    token=$(get_value TELEGRAM_BOT_TOKEN "${NOTIFY_ENV:-/opt/deploy/scripts/notify.env}")
    chat=$(get_value TELEGRAM_CHAT_ID "${NOTIFY_ENV:-/opt/deploy/scripts/notify.env}")
    if [ -z "$token" ] || [ -z "$chat" ]; then
        echo "Telegram not configured in ${NOTIFY_ENV:-notify.env}; skipping alert."
        return 0
    fi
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

# -----------------------------------------------------------------------------
# Service health checks (host-side TCP checks, no tools needed inside images)
# -----------------------------------------------------------------------------

# Each container and the port its app listens on inside the container.
SERVICE_PORTS=(
    "postgres-db:5432"
    "mariadb-db:3306"
    "adminer:8080"
    "redis:6379"
    "n8n-automation:5678"
    "activepieces-automation:80"
    "huginn-automation:3000"
    "php-webserver:9000"
    "sftp-server:22"
    "nginx-proxy:80"
)

container_ip() {
    docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' "$1" 2>/dev/null | awk '{print $1}'
}

tcp_open() {
    # Succeeds if a TCP connection to ip:port is accepted within 3 seconds.
    local ip="$1" port="$2"
    timeout 3 bash -c "exec 3<>/dev/tcp/$ip/$port" 2>/dev/null
}

wait_for_port() {
    # Waits until the container is running and its port accepts connections.
    local name="$1" port="$2" limit="${3:-180}"
    local waited=0 state ip
    while [ "$waited" -lt "$limit" ]; do
        state=$(docker inspect -f '{{.State.Status}}' "$name" 2>/dev/null || echo "missing")
        if [ "$state" == "running" ]; then
            ip=$(container_ip "$name")
            if [ -n "$ip" ] && tcp_open "$ip" "$port"; then
                return 0
            fi
        fi
        sleep 5
        waited=$((waited + 5))
    done
    return 1
}

check_all_services() {
    # Checks every entry in SERVICE_PORTS. Names of failures are left in FAILED_SERVICES.
    FAILED_SERVICES=""
    local entry name port
    for entry in "${SERVICE_PORTS[@]}"; do
        name="${entry%%:*}"
        port="${entry##*:}"
        if wait_for_port "$name" "$port" 180; then
            echo -e "${GREEN}  OK    $name (port $port)${NC}"
        else
            echo -e "${RED}  FAIL  $name (port $port not answering)${NC}"
            FAILED_SERVICES+="$name "
        fi
    done
    [ -z "$FAILED_SERVICES" ]
}

# -----------------------------------------------------------------------------
# Postgres 18 layout migration
# -----------------------------------------------------------------------------

# Moves a legacy data/postgres/data folder up one level (decision #13).
# All checks run first. If any check fails, nothing is stopped or moved, and the
# function returns 1, so the calling script stops.
# Returns 0 when there is nothing to do or the move succeeds.
migrate_postgres() {
    local deploy_root="$1"
    local postgres_data_dir="$deploy_root/data/postgres"
    local legacy_dir="$postgres_data_dir/data"

    # Nothing to convert: the legacy folder does not exist.
    if ! sudo test -d "$legacy_dir"; then
        return 0
    fi

    # --- Checks. Nothing is changed until every check passes. ------------------

    # Check 1: the legacy folder must be a real Postgres data directory.
    if ! sudo test -f "$legacy_dir/PG_VERSION"; then
        echo -e "${RED}Stopped: $legacy_dir has no PG_VERSION, so it is not a Postgres data folder.${NC}"
        echo "Nothing was changed. Inspect it with: sudo ls -la $legacy_dir"
        return 1
    fi

    # Check 2: the destination must not already hold database files.
    # The legacy folder itself is the only entry allowed to be present.
    local extra
    extra=$(sudo ls -A "$postgres_data_dir" 2>/dev/null | grep -vx "data" || true)
    if [ -n "$extra" ]; then
        echo -e "${RED}Stopped: $postgres_data_dir already contains files besides the legacy folder:${NC}"
        echo "$extra"
        echo "Nothing was changed. Move or remove these files yourself, then run setup again."
        return 1
    fi

    # --- Conversion. Checks passed. --------------------------------------------

    echo -e "${YELLOW}Converting legacy Postgres data structure to flat format...${NC}"

    local old_ver
    old_ver=$(sudo cat "$legacy_dir/PG_VERSION")
    if [ "$old_ver" != "18" ]; then
        echo -e "${YELLOW}WARNING: Existing Postgres data version is $old_ver. Upgrading to 18 requires a dump/restore or pg_upgrade.${NC}"
        echo -e "${YELLOW}This script will move your files, but Postgres 18 may fail to start.${NC}"
    fi

    # Stop Postgres before moving its files. Failure here is not fatal: the container may not exist yet.
    sudo docker compose \
        --env-file "$deploy_root/versions.env" \
        --env-file "$deploy_root/db/.env" \
        -f "$deploy_root/db/docker-compose.yml" stop postgres 2>/dev/null || true

    # Move every file, including hidden ones, up one level.
    if ! sudo bash -c "shopt -s dotglob; mv \"$legacy_dir\"/* \"$postgres_data_dir/\""; then
        echo -e "${RED}Moving Postgres files failed. Some files may already have moved.${NC}"
        echo -e "${RED}Manual intervention required. The legacy folder is at $legacy_dir.${NC}"
        return 1
    fi

    sudo rm -rf "$legacy_dir"
    # Postgres 18 Alpine image runs as uid 70 (verified with: docker run --entrypoint id postgres:18-alpine postgres).
    sudo chown -R 70:70 "$postgres_data_dir"
    echo -e "${GREEN}Postgres data structure conversion complete.${NC}"
    return 0
}
