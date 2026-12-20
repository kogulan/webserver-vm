#!/bin/bash

# Tests scripts/backup.sh with Docker, tar, and curl mocked. Nothing real is dumped or sent.
source "$(dirname "$0")/helpers.sh"
new_temp_root

SCRIPT="$REPO_ROOT/scripts/backup.sh"
CALLS="$TMP_ROOT/calls.log"
STDIN_LOG="$TMP_ROOT/curl_stdin.log"

# ---- Mocks -------------------------------------------------------------------

docker() {
    echo "docker $*" >> "$CALLS"
    if [[ "$*" == *mariadb-dump* && "${FAIL_MARIADB:-0}" == "1" ]]; then
        return 1
    fi
    echo "-- fake dump --"
}

gzip() { cat; }

find() { echo "find $*" >> "$CALLS"; }

tar() {
    # Records the command and the files each -C folder contains, and creates the archive file.
    echo "tar $*" >> "$CALLS"
    local prev="" arg
    for arg in "$@"; do
        if [ "$prev" == "-C" ] && [ -d "$arg" ]; then
            command find "$arg" -type f | sed 's/^/tar-member: /' >> "$CALLS"
        fi
        if [ "$prev" == "-czf" ]; then
            : > "$arg"
        fi
        prev="$arg"
    done
}

curl() {
    # Records the arguments, then the stdin config, which is where the token should be.
    echo "curl $*" >> "$CALLS"
    cat >> "$STDIN_LOG"
    return 0
}

# ---- Helpers -----------------------------------------------------------------

setup_env() {
    local name="$1"
    export DEPLOY_ROOT="$TMP_ROOT/$name/deploy"
    export DATA_DIR="$DEPLOY_ROOT/data"
    export BACKUP_DIR="$DEPLOY_ROOT/backups"
    export NOTIFY_ENV="$DEPLOY_ROOT/scripts/notify.env"
    rm -rf "$TMP_ROOT/$name"
    mkdir -p "$DATA_DIR/web_root" "$DEPLOY_ROOT/db" "$DEPLOY_ROOT/automation" \
             "$DEPLOY_ROOT/webserver" "$DEPLOY_ROOT/storage" "$DEPLOY_ROOT/scripts" "$BACKUP_DIR"
    echo "index" > "$DATA_DIR/web_root/index.php"
    echo "N8N_ENCRYPTION_KEY=test" > "$DEPLOY_ROOT/automation/.env"
    echo "MARIADB_ROOT_PASSWORD=test" > "$DEPLOY_ROOT/db/.env"
    echo "{}" > "$DEPLOY_ROOT/storage/sftp.json"
    : > "$CALLS"
    : > "$STDIN_LOG"
    unset FAIL_MARIADB
}

run_backup() {
    # Runs main() in a subshell, so the script's own set -e and traps stay contained.
    (
        source "$SCRIPT"
        main
    ) > "$TMP_ROOT/output.log" 2>&1
}

# ---- Tests -------------------------------------------------------------------

echo "Test 1: successful backup"
setup_env success
run_backup
assert_eq "0" "$?" "backup returns success"
assert_contains "$BACKUP_DIR/last_backup_status" "result=success" "status file records success"
assert_contains "$CALLS" "docker exec postgres-db" "PostgreSQL dump requested"
assert_contains "$CALLS" "docker exec mariadb-db" "MariaDB dump requested"
assert_contains "$CALLS" "--anchored --exclude=./postgres --exclude=./mariadb" "tar excludes are anchored to data/ (#16)"
assert_contains "$CALLS" "/secrets/automation/.env" "automation .env is in the archive (#8)"
assert_contains "$CALLS" "/secrets/db/.env" "db .env is in the archive (#8)"
assert_contains "$CALLS" "/secrets/storage/sftp.json" "sftp.json is in the archive (#8)"
assert_not_contains "$CALLS" "/secrets/scripts/notify.env" "notify.env is skipped when it does not exist"
assert_contains "$CALLS" "find $BACKUP_DIR -type f -mtime +7 -delete" "old backups cleaned with 7-day retention"
ARCHIVE=$(ls "$BACKUP_DIR"/files_*.tar.gz 2>/dev/null | head -n 1)
assert_eq "600" "$(stat -c %a "$ARCHIVE" 2>/dev/null)" "files archive is mode 600 (#8)"

echo ""
echo "Test 2: MariaDB dump failure stops the backup and records it (#9)"
setup_env mariadb_fail
export FAIL_MARIADB=1
run_backup
assert_eq "1" "$?" "backup returns failure"
assert_contains "$BACKUP_DIR/last_backup_status" "result=failed" "status file records failure"
assert_contains "$BACKUP_DIR/last_backup_status" "MariaDB dump" "status file names the failed step"
assert_not_contains "$CALLS" "tar -czf" "archive is not created after a failed dump"

echo ""
echo "Test 3: Telegram token goes through stdin, not the command line (#9)"
setup_env telegram
printf 'TELEGRAM_BOT_TOKEN=TESTTOKEN123\nTELEGRAM_CHAT_ID=945963412\n' > "$NOTIFY_ENV"
run_backup
assert_not_contains "$CALLS" "TESTTOKEN123" "token does not appear in curl arguments or the call log"
assert_contains "$STDIN_LOG" "botTESTTOKEN123/sendMessage" "token is passed to curl through stdin"
assert_contains "$STDIN_LOG" "Backup OK" "success message is sent"

echo ""
echo "Test 4: failure alert is sent through Telegram (#9)"
setup_env telegram_fail
printf 'TELEGRAM_BOT_TOKEN=TESTTOKEN123\nTELEGRAM_CHAT_ID=945963412\n' > "$NOTIFY_ENV"
export FAIL_MARIADB=1
run_backup
assert_contains "$STDIN_LOG" "Backup FAILED" "failure message is sent"

echo ""
finish
exit $?
