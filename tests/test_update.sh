#!/bin/bash

# Tests update.sh: the backup gate, the --skip-backup override, Telegram failure alerts,
# and the early check for utils.sh. Nothing is updated and no packages are touched.
source "$(dirname "$0")/helpers.sh"
new_temp_root

UPDATE="$REPO_ROOT/update.sh"
CALLS="$TMP_ROOT/calls.log"
STDIN_LOG="$TMP_ROOT/curl_stdin.log"

curl() {
    echo "curl $*" >> "$CALLS"
    cat >> "$STDIN_LOG"
    return 0
}

make_deploy() {
    # Creates a deploy folder with the real utils.sh and an empty backups folder.
    local root="$TMP_ROOT/$1"
    rm -rf "$root"
    mkdir -p "$root/scripts" "$root/backups"
    cp "$REPO_ROOT/scripts/utils.sh" "$root/scripts/utils.sh"
    echo "$root"
}

stub_backup() {
    # stub_backup root exit_code status_result
    # Writes a fake backup.sh that records that it ran, writes a status file, and exits with the given code.
    cat > "$1/scripts/backup.sh" <<EOF
#!/bin/bash
echo "backup stub called" >> "$CALLS"
echo "result=$3" > "$1/backups/last_backup_status"
exit $2
EOF
}

run_gate() {
    # run_gate root skip_flag
    # Loads update.sh without running main(), then runs only the backup gate.
    (
        export DEPLOY_ROOT="$1"
        export NOTIFY_ENV="$1/scripts/notify.env"
        source "$UPDATE"
        SKIP_BACKUP="$2"
        run_backup_gate
    ) > "$TMP_ROOT/out.log" 2>&1
}

echo "Test 1: update stops before anything runs when utils.sh is missing (#19)"
root="$TMP_ROOT/no_utils"
mkdir -p "$root"
DEPLOY_ROOT="$root" bash "$UPDATE" > "$TMP_ROOT/out1" 2>&1
assert_eq "1" "$?" "update exits with failure"
assert_contains "$TMP_ROOT/out1" "not found" "message explains that utils.sh is missing"

echo ""
echo "Test 2: backup failure stops the update before any change (#10)"
root=$(make_deploy backup_fail)
stub_backup "$root" 1 failed
: > "$CALLS"
run_gate "$root" 0
assert_eq "1" "$?" "update stops"
assert_contains "$TMP_ROOT/out.log" "backup failed" "message says the backup failed"
assert_contains "$CALLS" "backup stub called" "the backup was attempted first"

echo ""
echo "Test 3: backup that exits 0 but does not report success still stops the update (#10)"
root=$(make_deploy status_not_success)
stub_backup "$root" 0 failed
run_gate "$root" 0
assert_eq "1" "$?" "update stops"
assert_contains "$TMP_ROOT/out.log" "does not show success" "message says the status is not success"

echo ""
echo "Test 4: a missing backup script stops the update (#10)"
root=$(make_deploy no_backup_script)
run_gate "$root" 0
assert_eq "1" "$?" "update stops"
assert_contains "$TMP_ROOT/out.log" "backup script missing" "message says the backup script is missing"

echo ""
echo "Test 5: successful backup lets the update continue (#10)"
root=$(make_deploy backup_ok)
stub_backup "$root" 0 success
run_gate "$root" 0
assert_eq "0" "$?" "gate passes"
assert_contains "$TMP_ROOT/out.log" "Backup verified" "message confirms the backup was verified"

echo ""
echo "Test 6: --skip-backup runs without a backup, with a warning (#10)"
root=$(make_deploy skip)
stub_backup "$root" 1 failed
: > "$CALLS"
run_gate "$root" 1
assert_eq "0" "$?" "gate passes when skipping"
assert_contains "$TMP_ROOT/out.log" "--skip-backup" "warning names the override"
assert_not_contains "$CALLS" "backup stub called" "backup script was not run"

echo ""
echo "Test 7: a failed backup sends a Telegram alert when notify.env is set (#9)"
root=$(make_deploy alert)
stub_backup "$root" 1 failed
printf 'TELEGRAM_BOT_TOKEN=TESTTOKEN123\nTELEGRAM_CHAT_ID=945963412\n' > "$root/scripts/notify.env"
: > "$CALLS"
: > "$STDIN_LOG"
run_gate "$root" 0
assert_contains "$STDIN_LOG" "Update FAILED" "alert names the failed update"
assert_not_contains "$CALLS" "TESTTOKEN123" "token is not in curl arguments"

echo ""
finish
exit $?
