#!/bin/sh
# Run all tests
# Usage: ./tests/run_all.sh

SCRIPT_DIR=$(dirname "$0")
cd "$SCRIPT_DIR" || exit 1

echo "=============================================="
echo "  luci-app-timecontrol Quota Test Suite"
echo "=============================================="
echo ""

TOTAL_SUITES=0
PASSED_SUITES=0
FAILED_SUITES=0

run_suite() {
    local script="$1"
    local name="$2"
    
    TOTAL_SUITES=$((TOTAL_SUITES + 1))
    echo ">>> Running: $name"
    echo ""
    
    if ./"$script"; then
        PASSED_SUITES=$((PASSED_SUITES + 1))
    else
        FAILED_SUITES=$((FAILED_SUITES + 1))
    fi
    echo ""
}

# Run test suites
run_suite "test_quota.sh" "Core Library Tests"
run_suite "test_cli.sh" "CLI Tool Tests"

# Summary
echo "=============================================="
echo "  Test Suite Summary"
echo "=============================================="
echo "  Passed: $PASSED_SUITES / $TOTAL_SUITES"

if [ $FAILED_SUITES -gt 0 ]; then
    echo "  Failed: $FAILED_SUITES"
    exit 1
else
    echo "  All test suites passed!"
    exit 0
fi
