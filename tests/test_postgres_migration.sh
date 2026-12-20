#!/bin/bash

# Tests the real migrate_postgres from scripts/utils.sh (decision #20).
source "$(dirname "$0")/helpers.sh"
source "$REPO_ROOT/scripts/utils.sh"
new_temp_root

CALLS="$TMP_ROOT/calls.log"

# Privileged commands run directly, except docker and chown, which are only recorded.
sudo() {
    case "$1" in
        docker) echo "docker $*" >> "$CALLS"; return 0 ;;
        chown)  echo "chown $*" >> "$CALLS"; return 0 ;;
        *)      "$@" ;;
    esac
}

make_layout() {
    local root="$1"
    rm -rf "$root"
    mkdir -p "$root/data/postgres/data" "$root/db"
    : > "$root/db/docker-compose.yml"
    : > "$root/versions.env"
}

echo "Test 1: normal migration moves every file, including hidden ones"
ROOT="$TMP_ROOT/case1"
make_layout "$ROOT"
echo 18 > "$ROOT/data/postgres/data/PG_VERSION"
touch "$ROOT/data/postgres/data/.hidden_file" "$ROOT/data/postgres/data/normal_file"
: > "$CALLS"
migrate_postgres "$ROOT" > "$TMP_ROOT/out1" 2>&1
assert_eq "0" "$?" "migration returns success"
assert_file "$ROOT/data/postgres/PG_VERSION" "PG_VERSION moved up one level"
assert_file "$ROOT/data/postgres/.hidden_file" "hidden file moved"
assert_file "$ROOT/data/postgres/normal_file" "normal file moved"
assert_no_file "$ROOT/data/postgres/data" "legacy folder removed"
assert_contains "$CALLS" "chown -R 70:70 $ROOT/data/postgres" "ownership set to 70:70 (#14)"

echo ""
echo "Test 2: legacy folder without PG_VERSION is refused, nothing changes (#13)"
ROOT="$TMP_ROOT/case2"
make_layout "$ROOT"
touch "$ROOT/data/postgres/data/normal_file"
: > "$CALLS"
migrate_postgres "$ROOT" > "$TMP_ROOT/out2" 2>&1
assert_eq "1" "$?" "migration returns failure"
assert_file "$ROOT/data/postgres/data/normal_file" "legacy file left in place"
assert_no_file "$ROOT/data/postgres/normal_file" "no file was moved"
assert_eq "" "$(cat "$CALLS")" "no docker stop or chown was run"

echo ""
echo "Test 3: destination that already holds database files is refused (#13)"
ROOT="$TMP_ROOT/case3"
make_layout "$ROOT"
echo 18 > "$ROOT/data/postgres/data/PG_VERSION"
echo 18 > "$ROOT/data/postgres/PG_VERSION"
: > "$CALLS"
migrate_postgres "$ROOT" > "$TMP_ROOT/out3" 2>&1
assert_eq "1" "$?" "migration returns failure"
assert_file "$ROOT/data/postgres/data/PG_VERSION" "legacy data left in place"
assert_contains "$TMP_ROOT/out3" "Nothing was changed" "message says nothing was changed"
assert_eq "" "$(cat "$CALLS")" "no docker stop or chown was run"

echo ""
echo "Test 4: no legacy folder means nothing to do"
ROOT="$TMP_ROOT/case4"
make_layout "$ROOT"
rm -rf "$ROOT/data/postgres/data"
: > "$CALLS"
migrate_postgres "$ROOT" > "$TMP_ROOT/out4" 2>&1
assert_eq "0" "$?" "migration returns success when there is nothing to convert"
assert_eq "" "$(cat "$CALLS")" "no docker or chown calls when nothing to convert"

echo ""
finish
exit $?
