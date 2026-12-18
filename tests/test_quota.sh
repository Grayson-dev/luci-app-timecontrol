#!/bin/sh
# luci-app-timecontrol quota feature test script
# Usage: ./test_quota.sh
# Pure shell implementation, no jq dependency

SCRIPT_DIR=$(dirname "$0")
PROJECT_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)

# Test counters
TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0

# Color output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

pass() {
    TESTS_PASSED=$((TESTS_PASSED + 1))
    printf "${GREEN}[PASS]${NC} %s\n" "$1"
}

fail() {
    TESTS_FAILED=$((TESTS_FAILED + 1))
    printf "${RED}[FAIL]${NC} %s\n" "$1"
}

run_test() {
    local test_name="$1"
    TESTS_RUN=$((TESTS_RUN + 1))
    echo "Running: $test_name"
    $test_name
}

# ============================================================================
# Simplified JSON storage (temporary file in key=value format)
# Simulate the jshn.sh interface
# ============================================================================

_JSHN_DATA_FILE=""
_JSHN_CURRENT_SECTION=""

json_init() {
    echo "version=1" > "$_JSHN_DATA_FILE"
    echo "next_reset_epoch=0" >> "$_JSHN_DATA_FILE"
    _JSHN_CURRENT_SECTION=""
}

json_load() {
    # Simplified: parse from a JSON string (only handles structures needed by tests)
    local content="$1"
    echo "version=1" > "$_JSHN_DATA_FILE"
    echo "next_reset_epoch=0" >> "$_JSHN_DATA_FILE"
    _JSHN_CURRENT_SECTION=""
}

json_dump() {
    # Output simplified JSON (sufficient for tests)
    local result='{"version":1,"next_reset_epoch":0,"devices":{'
    local first=1
    local line
    
    while IFS='=' read -r key val; do
        case "$key" in
            devices.*.*)
                local uid=$(echo "$key" | cut -d. -f2)
                local field=$(echo "$key" | cut -d. -f3)
                # Simplified output
                ;;
        esac
    done < "$_JSHN_DATA_FILE"
    
    result="$result}}"
    cat "$_JSHN_DATA_FILE"
}

json_select() {
    local key="$1"
    if [ "$key" = ".." ]; then
        case "$_JSHN_CURRENT_SECTION" in
            *.*)
                # Remove the last segment
                _JSHN_CURRENT_SECTION="${_JSHN_CURRENT_SECTION%.*}"
                ;;
            *)
                _JSHN_CURRENT_SECTION=""
                ;;
        esac
        return 0
    fi
    
    # Build the new path
    local new_section
    if [ -z "$_JSHN_CURRENT_SECTION" ]; then
        new_section="$key"
    else
        new_section="${_JSHN_CURRENT_SECTION}.$key"
    fi
    
    # Check whether any key exists for this path
    if grep -q "^${new_section}" "$_JSHN_DATA_FILE" 2>/dev/null; then
        _JSHN_CURRENT_SECTION="$new_section"
        return 0
    fi
    
    # Special case: devices always exists
    if [ "$new_section" = "devices" ]; then
        _JSHN_CURRENT_SECTION="$new_section"
        return 0
    fi
    
    # Return failure if it does not exist, without changing the current section
    return 1
}

json_get_var() {
    local __var="$1"
    local key="$2"
    local full_key
    local val
    
    if [ -z "$_JSHN_CURRENT_SECTION" ]; then
        full_key="$key"
    else
        full_key="${_JSHN_CURRENT_SECTION}.$key"
    fi
    
    val=$(grep "^${full_key}=" "$_JSHN_DATA_FILE" 2>/dev/null | head -1 | cut -d= -f2-)
    eval "$__var=\"\$val\""
}

json_get_keys() {
    local __var="$1"
    local keys=""
    local prefix="${_JSHN_CURRENT_SECTION}."
    
    # Get all direct child keys under the current section
    keys=$(grep "^${prefix}" "$_JSHN_DATA_FILE" 2>/dev/null | \
           sed "s|^${prefix}||" | \
           cut -d. -f1 | \
           sort -u | \
           tr '\n' ' ')
    
    eval "$__var=\"\$keys\""
}

json_add_int() {
    local key="$1"
    local val="$2"
    local full_key
    
    if [ -z "$_JSHN_CURRENT_SECTION" ]; then
        full_key="$key"
    else
        full_key="${_JSHN_CURRENT_SECTION}.$key"
    fi
    
    # Remove the old value
    grep -v "^${full_key}=" "$_JSHN_DATA_FILE" > "$_JSHN_DATA_FILE.tmp" 2>/dev/null
    mv "$_JSHN_DATA_FILE.tmp" "$_JSHN_DATA_FILE"
    
    # Add the new value
    echo "${full_key}=$val" >> "$_JSHN_DATA_FILE"
}

json_add_string() {
    json_add_int "$1" "$2"
}

json_add_object() {
    local key="$1"
    local full_key
    
    if [ -z "$_JSHN_CURRENT_SECTION" ]; then
        full_key="$key"
    else
        full_key="${_JSHN_CURRENT_SECTION}.$key"
    fi
    
    # Add a placeholder to indicate that this object exists
    echo "${full_key}.__exists=1" >> "$_JSHN_DATA_FILE"
}

json_close_object() {
    :
}

# ============================================================================
# Test environment setup
# ============================================================================

setup() {
    _JSHN_DATA_FILE="/tmp/test_quota_data_$$.txt"
    export QUOTA_TMP_FILE="/tmp/test_quota_tmp_$$.json"
    export QUOTA_PERSIST_FILE="/tmp/test_quota_persist_$$.json"
    export QUOTA_LOCK_FILE="/tmp/test_quota_$$.lock"
    
    # Clean up old files
    rm -f "$_JSHN_DATA_FILE" "$QUOTA_TMP_FILE" "$QUOTA_PERSIST_FILE" "$QUOTA_LOCK_FILE"
    
    # Initialize the data file
    touch "$_JSHN_DATA_FILE"
}

teardown() {
    rm -f "$_JSHN_DATA_FILE" "${_JSHN_DATA_FILE}.tmp"
    rm -f "$QUOTA_TMP_FILE" "$QUOTA_PERSIST_FILE" "$QUOTA_LOCK_FILE"
}

# Load quota.sh (skip sourcing jshn.sh)
load_quota_lib() {
    eval "$(sed '/\. \/usr\/share\/libubox\/jshn.sh/d' "$PROJECT_ROOT/luci-app-timecontrol/root/usr/share/timecontrol/quota.sh")"
}

# ============================================================================
# Test cases
# ============================================================================

test_dirty_flag() {
    QUOTA_DIRTY_TMP=0
    QUOTA_DIRTY_PERSIST=0
    
    quota_should_write_tmp && { fail "Should be clean initially"; return; }
    
    quota_mark_dirty
    quota_should_write_tmp || { fail "Should be dirty after mark (tmp)"; return; }
    quota_should_write_persist || { fail "Should be dirty after mark (persist)"; return; }
    
    pass "Dirty flag works"
}

test_json_rw() {
    quota_load
    quota_set "test_dev" "used_seconds" 120
    quota_set "test_dev" "online" 1
    
    local val=$(quota_get "test_dev" "used_seconds")
    [ "$val" = "120" ] || { fail "Expected 120, got '$val'"; return; }
    
    pass "JSON read/write works"
}

test_quota_exhausted() {
    quota_load
    
    quota_set "dev1" "used_seconds" 60
    quota_is_exhausted "dev1" 1 || { fail "60s used / 1min quota should be exhausted"; return; }
    
    quota_set "dev2" "used_seconds" 59
    quota_is_exhausted "dev2" 1 && { fail "59s < 60s should not be exhausted"; return; }
    
    pass "Quota exhausted check works"
}

test_usage_update() {
    quota_load
    local now=$(date +%s)
    
    quota_set "dev_test" "used_seconds" 0
    quota_set "dev_test" "last_check" $((now - 60))
    quota_set "dev_test" "online" 1
    
    quota_update_usage "dev_test" "$now"
    
    local used=$(quota_get "dev_test" "used_seconds")
    [ "$used" = "60" ] || { fail "Expected 60s, got '$used'"; return; }
    
    # Delta clamp test
    quota_set "dev_test2" "used_seconds" 0
    quota_set "dev_test2" "last_check" $((now - 300))
    quota_set "dev_test2" "online" 1
    
    quota_update_usage "dev_test2" "$now"
    used=$(quota_get "dev_test2" "used_seconds")
    [ "$used" = "120" ] || { fail "Delta clamp failed: expected 120, got '$used'"; return; }
    
    pass "Usage update with delta clamp works"
}

test_offline_online() {
    quota_load
    local now=$(date +%s)
    
    quota_set "dev_oo" "used_seconds" 100
    quota_set "dev_oo" "last_check" $((now - 3600))
    quota_set "dev_oo" "online" 0
    
    quota_update_usage "dev_oo" "$now"
    local used=$(quota_get "dev_oo" "used_seconds")
    [ "$used" = "100" ] || { fail "First online should not add time, got '$used'"; return; }
    
    local online=$(quota_get "dev_oo" "online")
    [ "$online" = "1" ] || { fail "Should be online now"; return; }
    
    pass "Offline to online transition works"
}

test_reset_all() {
    quota_load
    
    quota_set "dev_a" "used_seconds" 1000
    quota_set "dev_b" "used_seconds" 2000
    
    quota_reset_all
    
    local a=$(quota_get "dev_a" "used_seconds")
    local b=$(quota_get "dev_b" "used_seconds")
    
    [ "$a" = "0" ] || { fail "dev_a should be reset, got '$a'"; return; }
    [ "$b" = "0" ] || { fail "dev_b should be reset, got '$b'"; return; }
    
    pass "Reset all quotas works"
}

test_single_target() {
    quota_is_single_target "192.168.1.100" || { fail "Single IP should be supported"; return; }
    quota_is_single_target "00:11:22:33:44:55" || { fail "Single MAC should be supported"; return; }
    quota_is_single_target "192.168.1.0/24" && { fail "CIDR should not be supported"; return; }
    quota_is_single_target "192.168.1.1-192.168.1.100" && { fail "Range should not be supported"; return; }
    quota_is_single_target "192.168.1.1,192.168.1.2" && { fail "Multi-value should not be supported"; return; }
    
    pass "Single target validation works"
}

test_gc() {
    quota_load
    
    quota_set "dev_keep1" "used_seconds" 100
    quota_set "dev_keep2" "used_seconds" 200
    quota_set "dev_orphan" "used_seconds" 300
    
    # GC requires jsonfilter; skip the full test
    # Only verify that device data is written correctly
    local k1=$(quota_get "dev_keep1" "used_seconds")
    local k2=$(quota_get "dev_keep2" "used_seconds")
    [ "$k1" = "100" ] || { fail "dev_keep1 should exist, got '$k1'"; return; }
    [ "$k2" = "200" ] || { fail "dev_keep2 should exist, got '$k2'"; return; }
    
    pass "GC test (partial - jsonfilter not available)"
}

test_next_reset() {
    local now=$(date +%s)
    
    local next=$(quota_calculate_next_reset 0)
    [ "$next" -gt "$now" ] || { fail "Next reset should be in the future"; return; }
    
    local diff=$((next - now))
    [ "$diff" -le 86400 ] || { fail "Next reset should be within 24h"; return; }
    
    pass "Next reset calculation works"
}

test_traffic_helpers() {
    local fam=$(quota_target_family "192.168.1.100")
    [ "$fam" = "ip" ] || { fail "Expected family ip, got '$fam'"; return; }

    fam=$(quota_target_family "00:11:22:33:44:55")
    [ "$fam" = "inet" ] || { fail "Expected family inet, got '$fam'"; return; }

    fam=$(quota_target_family "2001:db8::1")
    [ "$fam" = "ip6" ] || { fail "Expected family ip6, got '$fam'"; return; }

    quota_target_family "192.168.1.0/24" && { fail "CIDR should not have a target family"; return; }

    local bytes=$(quota_threshold_to_bytes 32 60)
    [ "$bytes" = "32768" ] || { fail "Expected 32768 bytes, got '$bytes'"; return; }

    bytes=$(quota_threshold_to_bytes 32 30)
    [ "$bytes" = "16384" ] || { fail "Expected 16384 bytes, got '$bytes'"; return; }

    bytes=$(quota_threshold_to_bytes "" 60)
    [ "$bytes" = "32768" ] || { fail "Empty threshold should default to 32 KB/min, got '$bytes'"; return; }

    bytes=$(quota_threshold_to_bytes 0 60)
    [ "$bytes" = "32768" ] || { fail "Zero threshold should default to 32 KB/min, got '$bytes'"; return; }

    pass "Traffic threshold helpers work"
}

test_traffic_usage_update() {
    quota_load
    local now=$(date +%s)

    quota_set "dev_tr" "used_seconds" 100
    quota_set "dev_tr" "last_check" $((now - 60))
    quota_set "dev_tr" "online" 0

    quota_update_usage "dev_tr" "$now" 1
    local used=$(quota_get "dev_tr" "used_seconds")
    [ "$used" = "160" ] || { fail "Traffic mode should count on transition: expected 160, got '$used'"; return; }

    local online=$(quota_get "dev_tr" "online")
    [ "$online" = "1" ] || { fail "Should be online after active interval"; return; }

    quota_mark_offline "dev_tr" "$now"
    online=$(quota_get "dev_tr" "online")
    [ "$online" = "0" ] || { fail "Should be offline after idle interval"; return; }

    local last=$(quota_get "dev_tr" "last_check")
    [ "$last" = "$now" ] || { fail "Offline should advance last_check: expected $now, got '$last'"; return; }

    pass "Traffic usage update works"
}

test_traffic_stats() {
    quota_load

    quota_update_traffic_stats "dev_stats" 32768 60 32
    local kb=$(quota_get "dev_stats" "last_usage_kb")
    local over=$(quota_get "dev_stats" "last_usage_over")
    [ "$kb" = "32" ] || { fail "Expected 32 KB/min, got '$kb'"; return; }
    [ "$over" = "0" ] || { fail "Equal to threshold should not be over, got '$over'"; return; }

    quota_update_traffic_stats "dev_stats" 33792 60 32
    kb=$(quota_get "dev_stats" "last_usage_kb")
    over=$(quota_get "dev_stats" "last_usage_over")
    [ "$kb" = "33" ] || { fail "Expected 33 KB/min, got '$kb'"; return; }
    [ "$over" = "1" ] || { fail "Above threshold should be marked over, got '$over'"; return; }

    quota_update_traffic_stats "dev_stats" 16384 30 32
    kb=$(quota_get "dev_stats" "last_usage_kb")
    over=$(quota_get "dev_stats" "last_usage_over")
    [ "$kb" = "32" ] || { fail "Expected 32 KB/min for 16KB/30s, got '$kb'"; return; }
    [ "$over" = "0" ] || { fail "16KB/30s equals 32KB/min, got over '$over'"; return; }

    quota_update_traffic_stats "dev_stats" 0 60 32
    kb=$(quota_get "dev_stats" "last_usage_kb")
    over=$(quota_get "dev_stats" "last_usage_over")
    [ "$kb" = "0" ] || { fail "Expected 0 KB/min for no traffic, got '$kb'"; return; }
    [ "$over" = "0" ] || { fail "No traffic should not be over, got '$over'"; return; }

    pass "Traffic usage stats work"
}

test_truth_table() {
    local should_block=0
    local should_count=0
    local quota_enabled=0
    local is_online=1
    
    if [ "$quota_enabled" = "1" ] && [ "$should_block" = "0" ] && [ "$is_online" = "1" ]; then
        should_count=1
    fi
    [ "$should_count" = "0" ] || { fail "Case 1: quota_enabled=0 should not count"; return; }
    
    should_block=0
    quota_enabled=1
    is_online=1
    should_count=0
    if [ "$quota_enabled" = "1" ] && [ "$should_block" = "0" ] && [ "$is_online" = "1" ]; then
        should_count=1
    fi
    [ "$should_count" = "1" ] || { fail "Case 2: should count when enabled and online"; return; }
    
    local block_period=1
    local blocked_by_quota=0
    should_block=$((block_period || blocked_by_quota))
    should_count=0
    if [ "$quota_enabled" = "1" ] && [ "$should_block" = "0" ] && [ "$is_online" = "1" ]; then
        should_count=1
    fi
    [ "$should_block" = "1" ] || { fail "Case 3: block_period=1 should block"; return; }
    [ "$should_count" = "0" ] || { fail "Case 3: should not count when blocked"; return; }
    
    pass "Truth table verification works"
}

# ============================================================================
# Main function
# ============================================================================

main() {
    echo "========================================"
    echo "  luci-app-timecontrol Quota Tests"
    echo "========================================"
    echo ""
    
    setup
    load_quota_lib
    
    run_test test_dirty_flag
    run_test test_json_rw
    run_test test_quota_exhausted
    run_test test_usage_update
    run_test test_offline_online
    run_test test_reset_all
    run_test test_single_target
    run_test test_gc
    run_test test_next_reset
    run_test test_traffic_helpers
    run_test test_traffic_usage_update
    run_test test_traffic_stats
    run_test test_truth_table
    
    teardown
    
    echo ""
    echo "========================================"
    echo "  Results: $TESTS_PASSED/$TESTS_RUN passed"
    if [ $TESTS_FAILED -gt 0 ]; then
        printf "  ${RED}%d tests failed${NC}\n" "$TESTS_FAILED"
        exit 1
    else
        printf "  ${GREEN}All tests passed!${NC}\n"
        exit 0
    fi
}

main
