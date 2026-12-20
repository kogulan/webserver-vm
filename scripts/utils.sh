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

migrate_postgres() {
    local deploy_root="$1"
    local postgres_data_dir="$deploy_root/data/postgres"

    if sudo test -d "$postgres_data_dir/data"; then
        # Ensure container is stopped before moving files
        # Try both with and without explicit file path to be compatible with setup and update scripts
        sudo docker compose \
            --env-file "$deploy_root/versions.env" \
            --env-file "$deploy_root/db/.env" \
            -f "$deploy_root/db/docker-compose.yml" stop postgres 2>/dev/null || true

        echo -e "${YELLOW}Converting legacy Postgres data structure to flat format...${NC}"

        # Check current version if exists to warn about major upgrade
        if sudo test -f "$postgres_data_dir/data/PG_VERSION"; then
            local old_ver
            old_ver=$(sudo cat "$postgres_data_dir/data/PG_VERSION")
            if [ "$old_ver" != "18" ]; then
                echo -e "${YELLOW}WARNING: Existing Postgres data version is $old_ver. Upgrading to 18 requires a dump/restore or pg_upgrade.${NC}"
                echo -e "${YELLOW}This script will move your files to the new structure, but Postgres 18 may fail to start.${NC}"
            fi
        fi

        # Move all files (including hidden ones) to the parent directory
        if sudo bash -c "shopt -s dotglob; mv \"$postgres_data_dir/data\"/* \"$postgres_data_dir/\" 2>/dev/null"; then
            sudo rm -rf "$postgres_data_dir/data"
            sudo chown -R 70:70 "$postgres_data_dir"
            echo -e "${GREEN}Postgres data structure conversion complete.${NC}"
        else
            # If mv failed, it might be because the directory was already empty or move failed.
            if [ -n "$(sudo ls -A "$postgres_data_dir/data" 2>/dev/null)" ]; then
                echo -e "${RED}Failed to move Postgres data files. Manual intervention may be required.${NC}"
            else
                sudo rm -rf "$postgres_data_dir/data"
            fi
        fi
    fi
}
