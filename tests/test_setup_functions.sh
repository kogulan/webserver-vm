#!/bin/bash

# Tests helper functions in setup.sh. setup.sh is sourced in a subshell for each test,
# so its set -euo pipefail cannot end the test run.
source "$(dirname "$0")/helpers.sh"
new_temp_root

export DEPLOY_ROOT="$TMP_ROOT/deploy"
export CONFIG_FILE="$DEPLOY_ROOT/.env"
mkdir -p "$DEPLOY_ROOT"

# Privileged commands run directly in tests.
sudo() { "$@"; }

run_setup_fn() {
    # Runs one setup.sh function with setup.sh loaded in a subshell.
    ( source "$REPO_ROOT/setup.sh"; "$@" )
}

echo "Test 1: get_secret reads values correctly"
printf 'KEY1=VALUE1\nKEY2=VALUE=WITH=EQUALS\nPREFIX_KEY=VALUE1\nKEY=VALUE2\nMULTI=FIRST\nMULTI=SECOND\nCRLF_KEY=VALUE\r\n' > "$TMP_ROOT/get.env"
assert_eq "VALUE1" "$(run_setup_fn get_secret KEY1 "$TMP_ROOT/get.env")" "reads a simple value"
assert_eq "VALUE=WITH=EQUALS" "$(run_setup_fn get_secret KEY2 "$TMP_ROOT/get.env")" "keeps '=' inside the value"
assert_eq "VALUE2" "$(run_setup_fn get_secret KEY "$TMP_ROOT/get.env")" "exact key match, not PREFIX_KEY"
assert_eq "FIRST" "$(run_setup_fn get_secret MULTI "$TMP_ROOT/get.env")" "first occurrence wins"
assert_eq "VALUE" "$(run_setup_fn get_secret CRLF_KEY "$TMP_ROOT/get.env")" "CRLF line endings are stripped"
assert_eq "" "$(run_setup_fn get_secret MISSING "$TMP_ROOT/get.env")" "missing key returns empty"

echo ""
echo "Test 2: set_file_value adds and updates keys without sed (#18)"
F="$TMP_ROOT/set.env"
: > "$F"
run_setup_fn set_file_value KEY1 VALUE1 "$F"
assert_contains "$F" "KEY1=VALUE1" "adds a new key to an empty file"
run_setup_fn set_file_value OTHER keep "$F"
run_setup_fn set_file_value KEY1 NEW1 "$F"
assert_contains "$F" "KEY1=NEW1" "updates an existing key"
assert_not_contains "$F" "KEY1=VALUE1" "old value is gone"
assert_contains "$F" "OTHER=keep" "other keys are kept"

echo ""
echo "Test 3: exact key matching (PREFIX_KEY is not changed by KEY)"
F="$TMP_ROOT/prefix.env"
echo "PREFIX_KEY=FAIL" > "$F"
run_setup_fn set_file_value KEY SUCCESS "$F"
assert_contains "$F" "PREFIX_KEY=FAIL" "prefix key unchanged"
assert_contains "$F" "KEY=SUCCESS" "exact key added"

echo ""
echo "Test 4: special characters are written literally (#18)"
F="$TMP_ROOT/special.env"
: > "$F"
run_setup_fn set_file_value SPECIAL 'val&ue/with\back$lash' "$F"
assert_contains "$F" 'SPECIAL=val&ue/with\back$lash' "&, /, \\ and \$ are written literally"

echo ""
echo "Test 5: a value containing a newline is refused (#18)"
F="$TMP_ROOT/newline.env"
: > "$F"
run_setup_fn set_file_value BAD $'line1\nline2' "$F" > "$TMP_ROOT/newline.out" 2>&1
assert_eq "1" "$?" "function returns failure"
assert_not_contains "$F" "BAD=" "nothing is written"

echo ""
echo "Test 6: replace_token does literal replacement (#18)"
F="$TMP_ROOT/token.conf"
echo "server_name __DOMAIN__;" > "$F"
run_setup_fn replace_token "__DOMAIN__" 'a&b\c.example' "$F"
assert_contains "$F" 'server_name a&b\c.example;' "replacement with &, \\ is literal"
assert_not_contains "$F" "__DOMAIN__" "token is gone"

echo ""
echo "Test 7: secure_secret_files sets every secret file to 600 (#4)"
mkdir -p "$DEPLOY_ROOT/db" "$DEPLOY_ROOT/automation" "$DEPLOY_ROOT/webserver" "$DEPLOY_ROOT/storage"
for f in "$CONFIG_FILE" "$DEPLOY_ROOT/db/.env" "$DEPLOY_ROOT/automation/.env" \
         "$DEPLOY_ROOT/webserver/.env" "$DEPLOY_ROOT/storage/sftp.json"; do
    echo "secret" > "$f"
    chmod 644 "$f"
done
run_setup_fn secure_secret_files
for f in "$CONFIG_FILE" "$DEPLOY_ROOT/db/.env" "$DEPLOY_ROOT/automation/.env" \
         "$DEPLOY_ROOT/webserver/.env" "$DEPLOY_ROOT/storage/sftp.json"; do
    assert_eq "600" "$(stat -c %a "$f")" "mode 600 on ${f#"$DEPLOY_ROOT"/}"
done

echo ""
finish
exit $?
