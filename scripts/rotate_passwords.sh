#!/bin/bash

# =============================================================================
# Password rotation
#   Rotates the database passwords and the SFTP passwords:
#     1. Saves a copy of the current secret files (readable by root only).
#     2. Changes the passwords inside PostgreSQL and MariaDB, using the current ones.
#     3. Writes the new values to the config files.
#     4. Recreates the containers so they start with the new values.
#     5. Checks every service answers, and sends a Telegram message (no secrets in it).
#
#   Encryption keys (N8N_ENCRYPTION_KEY, AP_ENCRYPTION_KEY) are NOT rotated.
#   Changing them makes stored n8n and Activepieces credentials unreadable.
#
# Usage:
#   sudo bash /opt/deploy/scripts/rotate_passwords.sh             (restart containers)
#   sudo bash /opt/deploy/scripts/rotate_passwords.sh --reboot    (also reboot the server)
# =============================================================================

set -euo pipefail

DEPLOY_ROOT="${DEPLOY_ROOT:-/opt/deploy}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export NOTIFY_ENV="$DEPLOY_ROOT/scripts/notify.env"
HOST_LABEL="$(hostname)"
REBOOT=0
SNAP=""

# Shared helpers: colors, get_value, send_telegram, check_all_services.
# shellcheck disable=SC1091  # path is computed at runtime
source "$SCRIPT_DIR/utils.sh"

# Config helpers (set_file_value, replace_token, secure_secret_files, CONFIG_FILE) live in setup.sh.
# Loading setup.sh only defines functions. Its main() runs only when setup.sh is run directly.
# shellcheck disable=SC1091  # path is computed at runtime
source "$DEPLOY_ROOT/setup.sh"

die() {
    echo -e "${RED}$1${NC}" >&2
    send_telegram "❌ Password rotation FAILED on $HOST_LABEL: $1"
    exit 1
}

compose() {
    local args=(--env-file "$DEPLOY_ROOT/versions.env")
    [ -f "$PWD/.env" ] && args+=(--env-file "$PWD/.env")
    docker compose "${args[@]}" "$@"
}

take_snapshot() {
    SNAP="$DEPLOY_ROOT/backups/secrets_before_rotation_$(date +%Y%m%d_%H%M%S)"
    mkdir -p "$SNAP"
    chmod 700 "$SNAP"
    local f
    for f in .env db/.env automation/.env webserver/.env storage/sftp.json; do
        mkdir -p "$SNAP/$(dirname "$f")"
        cp -p "$DEPLOY_ROOT/$f" "$SNAP/$f"
    done
    chmod -R go-rwx "$SNAP"
    echo "Current secret files saved to $SNAP"
}

main() {
    if [ "$EUID" -ne 0 ]; then
        echo "Run this script with sudo." >&2
        exit 1
    fi

    local arg
    for arg in "$@"; do
        case "$arg" in
            --reboot) REBOOT=1 ;;
            *) echo "Unknown option: $arg" >&2; exit 1 ;;
        esac
    done

    echo -e "${RED}This changes all database and SFTP passwords, then restarts the containers.${NC}"
    echo "Anyone using SFTP or a database tool directly will need the new values."
    echo "Current passwords are saved first, in $DEPLOY_ROOT/backups/."
    read -r -p "Type ROTATE to continue: " answer
    if [ "$answer" != "ROTATE" ]; then
        echo "Cancelled. Nothing was changed."
        exit 1
    fi

    # Any unexpected error stops here and reports where the old secrets are.
    trap 'die "unexpected error at line $LINENO. Old secrets are saved in ${SNAP:-(not yet saved)}."' ERR

    # Current values, needed to authenticate and to replace the SFTP passwords.
    local old_db_root old_sftp_web old_sftp_files
    old_db_root=$(get_value MARIADB_ROOT_PASSWORD "$DEPLOY_ROOT/db/.env")
    old_sftp_web=$(get_value SFTP_WEB_PASS "$DEPLOY_ROOT/.env")
    old_sftp_files=$(get_value SFTP_FILES_PASS "$DEPLOY_ROOT/.env")
    [ -n "$old_db_root" ] && [ -n "$old_sftp_web" ] && [ -n "$old_sftp_files" ] \
        || die "current passwords not found in the config files. Nothing was changed."

    take_snapshot

    # New values. Same format as setup.sh: random hex.
    local new_db_root new_web_db new_n8n_db new_ap_db new_huginn_db new_sftp_web new_sftp_files
    new_db_root=$(openssl rand -hex 12)
    new_web_db=$(openssl rand -hex 12)
    new_n8n_db=$(openssl rand -hex 12)
    new_ap_db=$(openssl rand -hex 12)
    new_huginn_db=$(openssl rand -hex 12)
    new_sftp_web=$(openssl rand -hex 12)
    new_sftp_files=$(openssl rand -hex 12)

    echo "Changing PostgreSQL passwords..."
    {
        printf '%s\n' "$old_db_root"
        cat <<SQL
ALTER USER admin WITH PASSWORD '$new_db_root';
ALTER USER n8n_user WITH PASSWORD '$new_n8n_db';
ALTER USER ap_user WITH PASSWORD '$new_ap_db';
ALTER USER huginn_user WITH PASSWORD '$new_huginn_db';
SQL
    } | docker exec -i postgres-db sh -c 'read -r PGPASSWORD; export PGPASSWORD; psql -v ON_ERROR_STOP=1 -U admin -d postgres' > /dev/null

    echo "Changing MariaDB passwords..."
    {
        printf '%s\n' "$old_db_root"
        cat <<SQL
ALTER USER 'root'@'localhost' IDENTIFIED BY '$new_db_root';
ALTER USER IF EXISTS 'root'@'%' IDENTIFIED BY '$new_db_root';
ALTER USER 'web_app_user'@'%' IDENTIFIED BY '$new_web_db';
FLUSH PRIVILEGES;
SQL
    } | docker exec -i mariadb-db sh -c 'read -r MYSQL_PWD; export MYSQL_PWD; mariadb -u root' > /dev/null

    echo "Updating config files..."
    set_file_value MARIADB_ROOT_PASSWORD "$new_db_root" "$DEPLOY_ROOT/db/.env"
    set_file_value POSTGRES_PASSWORD "$new_db_root" "$DEPLOY_ROOT/db/.env"
    set_file_value MARIADB_ROOT_PASSWORD "$new_db_root" "$DEPLOY_ROOT/webserver/.env"
    set_file_value POSTGRES_PASSWORD "$new_db_root" "$DEPLOY_ROOT/webserver/.env"
    set_file_value WEB_DB_PASS "$new_web_db" "$DEPLOY_ROOT/webserver/.env"
    set_file_value N8N_DB_PASS "$new_n8n_db" "$DEPLOY_ROOT/automation/.env"
    set_file_value AP_DB_PASS "$new_ap_db" "$DEPLOY_ROOT/automation/.env"
    set_file_value HUGINN_DB_PASS "$new_huginn_db" "$DEPLOY_ROOT/automation/.env"
    set_file_value SFTP_WEB_PASS "$new_sftp_web" "$DEPLOY_ROOT/.env"
    set_file_value SFTP_FILES_PASS "$new_sftp_files" "$DEPLOY_ROOT/.env"
    replace_token "$old_sftp_web" "$new_sftp_web" "$DEPLOY_ROOT/storage/sftp.json"
    replace_token "$old_sftp_files" "$new_sftp_files" "$DEPLOY_ROOT/storage/sftp.json"
    secure_secret_files

    echo "Recreating containers with the new values..."
    local svc
    for svc in db automation webserver storage; do
        (cd "$DEPLOY_ROOT/$svc" && compose up -d --force-recreate) || die "could not restart the $svc stack"
    done

    echo "Checking services..."
    if ! check_all_services; then
        die "these services are not answering after rotation: $FAILED_SERVICES. Old secrets are in $SNAP."
    fi

    send_telegram "✅ Passwords rotated on $HOST_LABEL at $(date '+%Y-%m-%d %H:%M'). All services are answering."

    echo ""
    echo "Done. The old secret copies are in $SNAP."
    echo "Delete that folder once you have confirmed everything works."

    if [ "$REBOOT" -eq 1 ]; then
        echo "Rebooting in 10 seconds..."
        sleep 10
        reboot
    fi
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
