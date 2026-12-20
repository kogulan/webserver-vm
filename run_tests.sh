#!/bin/bash

# Test runner: runs every test file in tests/, then ShellCheck on the scripts.
# Run from the repo root:  bash run_tests.sh

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'

echo "========================================"
echo "      Running Shell Unit Tests"
echo "========================================"

TOTAL_PASSED=0
TOTAL_FAILED=0
TEST_FILES=(tests/test_*.sh)

for test_file in "${TEST_FILES[@]}"; do
    if [[ ! -f "$test_file" ]]; then continue; fi

    echo -e "\n--- Executing $test_file ---"
    if bash "$test_file"; then
        echo -e "${GREEN}Result: SUCCESS${NC}"
        TOTAL_PASSED=$((TOTAL_PASSED + 1))
    else
        echo -e "${RED}Result: FAILED${NC}"
        TOTAL_FAILED=$((TOTAL_FAILED + 1))
    fi
done

echo -e "\n--- ShellCheck ---"
if ! command -v shellcheck >/dev/null 2>&1; then
    echo -e "${RED}shellcheck is not installed. Install it with: sudo apt install -y shellcheck${NC}"
    TOTAL_FAILED=$((TOTAL_FAILED + 1))
else
    # SC1091 ("cannot follow sourced file") is skipped on purpose: scripts load
    # scripts/utils.sh through a path computed at runtime, which ShellCheck cannot follow.
    # Every other finding fails the run.
    if shellcheck -e SC1091 setup.sh update.sh scripts/*.sh; then
        echo -e "${GREEN}Result: SUCCESS${NC}"
        TOTAL_PASSED=$((TOTAL_PASSED + 1))
    else
        echo -e "${RED}Result: FAILED${NC}"
        TOTAL_FAILED=$((TOTAL_FAILED + 1))
    fi
fi

echo -e "\n========================================"
echo -e "Final Summary:"
echo -e "  Passed: $TOTAL_PASSED"
echo -e "  Failed: $TOTAL_FAILED"
echo "========================================"

if [[ $TOTAL_FAILED -gt 0 ]]; then
    exit 1
fi
