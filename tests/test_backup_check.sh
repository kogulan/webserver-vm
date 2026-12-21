#!/bin/bash

# Tests scripts/check_backup_age.sh with curl mocked. Nothing is sent.
source "$(dirname "$0")/helpers.sh"
new_temp_root

SCRIPT="$REPO_ROOT/scripts/check_backup_age.sh"
STDIN_LOG="$TMP_ROOT/curl_stdin.log"

curl() {
    cat >> "$STDIN_LOG"
    return 0
}

setup_case() {
    # setup_case name
    local name="$1"
    export DEPLOY_ROOT="$TMP_ROOT/$name/deploy"
    export BACKUP_DIR="$DEPLOY_ROOT/backups"
    export NOTIFY_ENV="$DEPLOY_ROOT/scripts/notify.env"
    rm -rf "$TMP_ROOT/$name"
    mkdir -p "$BACKUP_DIR" "$DEPLOY_ROOT/scripts"
    printf 'TELEGRAM_BOT_TOKEN=TESTTOKEN123\nTELEGRAM_CHAT_ID=945963412\n' > "$NOTIFY_ENV"
    : > "$STDIN_LOG"
}

run_check() {
    (
        source "$SCRIPT"
        main
    ) > "$TMP_ROOT/out.log" 2>&1
}

echo "Test 1: no backup recorded yet raises an alert"
setup_case none
run_check
assert_eq "1" "$?" "check reports a problem"
assert_contains "$STDIN_LOG" "no backup has been recorded yet" "alert says no backup is recorded"

echo ""
echo "Test 2: most recent backup failed raises an alert"
setup_case failed
printf 'result=failed\ntime=2026-12-20 10:00:00\ndetail=PostgreSQL dump\n' > "$BACKUP_DIR/last_backup_status"
date +%s > "$BACKUP_DIR/last_success_epoch"
run_check
assert_eq "1" "$?" "check reports a problem"
assert_contains "$STDIN_LOG" "most recent backup failed (PostgreSQL dump)" "alert names the failed step"

echo ""
echo "Test 3: last successful backup older than 8 days raises an alert (#9)"
setup_case stale
printf 'result=success\ntime=2026-12-01 02:00:00\ndetail=x\n' > "$BACKUP_DIR/last_backup_status"
echo $(( $(date +%s) - 10 * 86400 )) > "$BACKUP_DIR/last_success_epoch"
run_check
assert_eq "1" "$?" "check reports a problem"
assert_contains "$STDIN_LOG" "last successful backup was 10 days ago" "alert gives the age in days"

echo ""
echo "Test 4: recent successful backup stays quiet"
setup_case fresh
printf 'result=success\ntime=2026-12-20 02:00:00\ndetail=x\n' > "$BACKUP_DIR/last_backup_status"
date +%s > "$BACKUP_DIR/last_success_epoch"
run_check
assert_eq "0" "$?" "check passes"
assert_contains "$TMP_ROOT/out.log" "Backup check OK" "output confirms the backup is recent"
assert_eq "" "$(cat "$STDIN_LOG")" "no Telegram message is sent"

echo ""
echo "Test 5: the Telegram token is passed through stdin (#9)"
setup_case token
echo "result=failed" > "$BACKUP_DIR/last_backup_status"
run_check
assert_contains "$STDIN_LOG" "botTESTTOKEN123/sendMessage" "token is sent to curl through stdin"

echo ""
finish
exit $?
