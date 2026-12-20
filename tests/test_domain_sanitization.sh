#!/bin/bash

# Tests sanitize_domain from scripts/utils.sh, the one shared copy (decision #22).
source "$(dirname "$0")/helpers.sh"
source "$REPO_ROOT/scripts/utils.sh"

echo "Test: sanitize_domain"
check() {
    assert_eq "$2" "$(sanitize_domain "$1")" "sanitize '$1' -> '$2'"
}
check "example.com" "example.com"
check "http://example.com" "example.com"
check "https://example.com" "example.com"
check "https://example.com/" "example.com"
check "HTTP://EXAMPLE.COM" "EXAMPLE.COM"
check "https://sub.example.com/path" "sub.example.com/path"

echo ""
echo "Test: no duplicate copies of sanitize_domain"
assert_eq "0" "$(grep -c 'sanitize_domain()' "$REPO_ROOT/setup.sh" || true)" "setup.sh does not define its own copy"
assert_eq "0" "$(grep -c 'sanitize_domain()' "$REPO_ROOT/scripts/ssl_setup.sh" || true)" "ssl_setup.sh does not define its own copy"

echo ""
finish
exit $?
