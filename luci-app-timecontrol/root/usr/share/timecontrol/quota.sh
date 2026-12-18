#!/bin/sh
# luci-app-timecontrol quota core library
# Version: 1.1.0
# Date: 2026-01-18
# Fixes: Oracle review P0 issues

# ============================================================================
# Constant definitions
# ============================================================================
QUOTA_TMP_FILE="/tmp/timecontrol_quota.json"
QUOTA_PERSIST_FILE="/etc/timecontrol_quota.json"
QUOTA_LOCK_FILE="/var/lock/timecontrol_quota.lock"
# Keep separate dirty flags and hashes for /tmp and /etc to avoid interference
QUOTA_DIRTY_TMP=0
QUOTA_DIRTY_PERSIST=0
QUOTA_LAST_HASH_TMP=""
QUOTA_LAST_HASH_PERSIST=""

# Load the OpenWrt JSON library
. /usr/share/libubox/jshn.sh

# ============================================================================
# Numeric sanitization utility functions
# ============================================================================

# Normalize input to an integer; return the default for non-numeric input
# Parameters: input value [default=0]
# Output: plain integer
_to_int() {
    local val="$1"
    local default="${2:-0}"

    # Strip leading and trailing whitespace
    val=$(echo "$val" | tr -d ' \t\n\r')

    # Return default for empty value
    [ -z "$val" ] && { echo "$default"; return; }

    # Remove leading zeros (avoid octal issues)
    # Preserve the minus sign, remove leading zeros from the numeric part
    case "$val" in
        -*)
            local sign="-"
            local num="${val#-}"
            # Remove leading zeros
            while [ "${num#0}" != "$num" ] && [ "${#num}" -gt 1 ]; do
                num="${num#0}"
            done
            # Check whether it is purely numeric
            case "$num" in
                ''|*[!0-9]*) echo "$default"; return ;;
            esac
            echo "${sign}${num}"
            ;;
        *)
            # Remove leading zeros
            while [ "${val#0}" != "$val" ] && [ "${#val}" -gt 1 ]; do
                val="${val#0}"
            done
            # Check whether it is purely numeric
            case "$val" in
                ''|*[!0-9]*) echo "$default"; return ;;
            esac
            echo "$val"
            ;;
    esac
}

# ============================================================================
# File lock (flock)
# ============================================================================

# Acquire an exclusive lock
quota_lock() {
    # Check whether flock is available
    if ! command -v flock >/dev/null 2>&1; then
        # flock unavailable; use a simple file lock
        local lockdir="$(dirname "$QUOTA_LOCK_FILE")"
        mkdir -p "$lockdir" 2>/dev/null
        while ! mkdir "$QUOTA_LOCK_FILE.dir" 2>/dev/null; do
            sleep 1
        done
        return 0
    fi

    mkdir -p "$(dirname "$QUOTA_LOCK_FILE")" 2>/dev/null
    exec 200>"$QUOTA_LOCK_FILE"
    flock -x 200
}

# Release the lock
quota_unlock() {
    if ! command -v flock >/dev/null 2>&1; then
        rmdir "$QUOTA_LOCK_FILE.dir" 2>/dev/null
        return 0
    fi

    flock -u 200
    exec 200>&-
}

# ============================================================================
# Dirty flag management
# ============================================================================

quota_mark_dirty() {
    QUOTA_DIRTY_TMP=1
    QUOTA_DIRTY_PERSIST=1
}

quota_should_write_tmp() {
    [ "${QUOTA_DIRTY_TMP:-0}" = "1" ] && return 0
    return 1
}

quota_should_write_persist() {
    [ "${QUOTA_DIRTY_PERSIST:-0}" = "1" ] && return 0
    return 1
}

# ============================================================================
# JSON read/write
# ============================================================================

# Initialize an empty quota structure
_quota_init_empty() {
    json_init
    json_add_int "version" 1
    json_add_int "next_reset_epoch" 0
    json_add_object "devices"
    json_close_object
    quota_mark_dirty
    QUOTA_LAST_HASH_TMP=""
    QUOTA_LAST_HASH_PERSIST=""
}

# Load quota state from file into memory
# Prefer reading from /tmp; fall back to /etc if /tmp is corrupted
quota_load() {
    local content=""
    local loaded=0

    # Try /tmp
    if [ -f "$QUOTA_TMP_FILE" ]; then
        content=$(cat "$QUOTA_TMP_FILE" 2>/dev/null)
        if [ -n "$content" ]; then
            json_init
            if json_load "$content" 2>/dev/null; then
                loaded=1
            fi
        fi
    fi

    # /tmp failed; try /etc
    if [ "$loaded" != "1" ] && [ -f "$QUOTA_PERSIST_FILE" ]; then
        content=$(cat "$QUOTA_PERSIST_FILE" 2>/dev/null)
        if [ -n "$content" ]; then
            json_init
            if json_load "$content" 2>/dev/null; then
                loaded=1
                # Restored from persistent state; mark dirty to write back to /tmp
                quota_mark_dirty
            fi
        fi
    fi

    # Both failed; initialize an empty structure
    if [ "$loaded" != "1" ]; then
        _quota_init_empty
        return 0
    fi

    # After successful load, update both hash baselines (avoid false change detection)
    local current_hash
    if command -v md5sum >/dev/null 2>&1; then
        current_hash=$(json_dump 2>/dev/null | md5sum | cut -d' ' -f1)
        QUOTA_LAST_HASH_TMP="$current_hash"
        QUOTA_LAST_HASH_PERSIST="$current_hash"
    fi
}

quota_serialize() {
    json_dump 2>/dev/null
}

# Get a device field value
# Parameters: uid field name
# Returns: field value (empty string on failure)
quota_get() {
    local uid="$1"
    local field="$2"
    local value=""

    {
        json_select "devices" || { echo ""; return 1; }
        if json_select "$uid"; then
            json_get_var value "$field"
            json_select ..
        fi
        json_select ..
    } 2>/dev/null

    echo "$value"
}

# Set a device field value and mark dirty
# Parameters: uid field name value
quota_set() {
    local uid="$1"
    local field="$2"
    local val="$3"

    {
        # Enter the devices object
        if ! json_select "devices"; then
            # devices does not exist; create it at root
            json_add_object "devices"
            json_close_object
            json_select "devices" || return 1
        fi

        # Check whether the device exists
        if ! json_select "$uid"; then
            # Device does not exist; create a new device object
            json_add_object "$uid"
            json_add_string "target" ""
            json_add_int "used_seconds" 0
            json_add_int "last_check" 0
            json_add_int "online" 0
            json_add_int "last_usage_kb" 0
            json_add_int "last_usage_over" 0
            json_close_object
            json_select "$uid" || { json_select ..; return 1; }
        fi

        # Set field value (sanitize numeric types)
        case "$field" in
            used_seconds|last_check|online|last_usage_kb|last_usage_over)
                val=$(_to_int "$val" 0)
                json_add_int "$field" "$val"
                ;;
            *)
                json_add_string "$field" "$val"
                ;;
        esac

        json_select ..
        json_select ..
    } 2>/dev/null

    quota_mark_dirty
}

# Get a global field value
quota_get_global() {
    local field="$1"
    local value=""
    json_get_var value "$field" 2>/dev/null
    echo "$value"
}

# Set a global field value
quota_set_global() {
    local field="$1"
    local val="$2"

    {
        case "$field" in
            version|next_reset_epoch)
                val=$(_to_int "$val" 0)
                json_add_int "$field" "$val"
                ;;
            *)
                json_add_string "$field" "$val"
                ;;
        esac
    } 2>/dev/null

    quota_mark_dirty
}

# ============================================================================
# Atomic writes
# ============================================================================

quota_write() {
    local content="$1"
    local target="$2"
    local tmp
    local dir

    dir="$(dirname "$target")"
    mkdir -p "$dir" 2>/dev/null

    tmp="$(mktemp "$dir/.quota.XXXXXX")" || return 1
    printf '%s\n' "$content" > "$tmp" || {
        rm -f "$tmp"
        return 1
    }
    chmod 0644 "$tmp" 2>/dev/null
    mv "$tmp" "$target" || {
        rm -f "$tmp"
        return 1
    }
    return 0
}

# Write the /etc persistent file (separate dirty flag and hash)
quota_persist() {
    local content
    local new_hash

    quota_should_write_persist || return 0

    content=$(quota_serialize)

    if command -v md5sum >/dev/null 2>&1; then
        new_hash=$(printf '%s' "$content" | md5sum | cut -d' ' -f1)
        if [ "$new_hash" = "$QUOTA_LAST_HASH_PERSIST" ]; then
            QUOTA_DIRTY_PERSIST=0
            return 0
        fi
    fi

    quota_write "$content" "$QUOTA_PERSIST_FILE" || return 1
    QUOTA_LAST_HASH_PERSIST="$new_hash"
    QUOTA_DIRTY_PERSIST=0
    return 0
}

# Write the /tmp temporary file (separate dirty flag and hash)
quota_flush() {
    local content
    local new_hash

    quota_should_write_tmp || return 0

    content=$(quota_serialize)

    if command -v md5sum >/dev/null 2>&1; then
        new_hash=$(printf '%s' "$content" | md5sum | cut -d' ' -f1)
        if [ "$new_hash" = "$QUOTA_LAST_HASH_TMP" ]; then
            QUOTA_DIRTY_TMP=0
            return 0
        fi
    fi

    quota_write "$content" "$QUOTA_TMP_FILE" || return 1
    QUOTA_LAST_HASH_TMP="$new_hash"
    QUOTA_DIRTY_TMP=0
    return 0
}

# ============================================================================
# Quota calculations
# ============================================================================

# Check whether the device quota is exhausted
quota_is_exhausted() {
    local uid="$1"
    local quota_minutes="$2"
    local used_seconds
    local quota_seconds

    quota_minutes=$(_to_int "$quota_minutes" 0)
    used_seconds=$(_to_int "$(quota_get "$uid" "used_seconds")" 0)
    quota_seconds=$((quota_minutes * 60))

    [ "$used_seconds" -ge "$quota_seconds" ] && return 0
    return 1
}

# Update device usage
# Parameters: uid now [count_on_transition]
# count_on_transition=1 is used by traffic-based accounting so that an
# isolated active interval is counted even after an idle interval.
quota_update_usage() {
    local uid="$1"
    local now="$2"
    local count_on_transition="${3:-0}"
    local was_online
    local last_check
    local delta
    local used

    now=$(_to_int "$now" 0)
    was_online=$(_to_int "$(quota_get "$uid" "online")" 0)
    last_check=$(_to_int "$(quota_get "$uid" "last_check")" 0)

    # Just transitioned from offline to online; reset the timing start point
    if [ "$was_online" != "1" ]; then
        if [ "$count_on_transition" = "1" ]; then
            delta=$((now - last_check))
            [ "$delta" -gt 120 ] && delta=120
            [ "$delta" -lt 0 ] && delta=0
            if [ "$delta" -gt 0 ]; then
                used=$(_to_int "$(quota_get "$uid" "used_seconds")" 0)
                quota_set "$uid" "used_seconds" "$((used + delta))"
            fi
        fi
        quota_set "$uid" "last_check" "$now"
        quota_set "$uid" "online" 1
        return 0
    fi

    # Continuously online; accumulate time (capped at 120 seconds to prevent jumps)
    delta=$((now - last_check))
    [ "$delta" -gt 120 ] && delta=120
    [ "$delta" -lt 0 ] && delta=0

    if [ "$delta" -gt 0 ]; then
        used=$(_to_int "$(quota_get "$uid" "used_seconds")" 0)
        quota_set "$uid" "used_seconds" "$((used + delta))"
        quota_set "$uid" "last_check" "$now"
    fi
}

# Mark device offline
# Parameters: uid [now]
# When now is given, last_check is advanced so idle time is never counted
# when traffic-based accounting resumes later.
quota_mark_offline() {
    local uid="$1"
    local now="${2:-}"
    local was_online

    if [ -n "$now" ]; then
        quota_set "$uid" "last_check" "$(_to_int "$now" 0)"
    fi

    was_online=$(_to_int "$(quota_get "$uid" "online")" 0)
    if [ "$was_online" = "1" ]; then
        quota_set "$uid" "online" 0
    fi
}

# Reset quotas for all devices
quota_reset_all() {
    local now
    local uids
    local uid

    now=$(date +%s)
    now=$(_to_int "$now" 0)

    {
        json_select "devices" || return 0
        json_get_keys uids

        for uid in $uids; do
            json_select "$uid" || continue
            json_add_int "used_seconds" 0
            json_add_int "last_check" "$now"
            json_add_int "online" 0
            json_add_int "last_usage_kb" 0
            json_add_int "last_usage_over" 0
            json_select ..
        done

        json_select ..
    } 2>/dev/null

    quota_mark_dirty
}

# Calculate the epoch time of the next quota reset
quota_calculate_next_reset() {
    local reset_hour="$1"
    local now
    local today_start
    local reset_today
    local tomorrow_reset

    reset_hour=$(_to_int "$reset_hour" 0)
    # Clamp range to 0-23
    [ "$reset_hour" -lt 0 ] && reset_hour=0
    [ "$reset_hour" -gt 23 ] && reset_hour=0

    now=$(date +%s)
    now=$(_to_int "$now" 0)

    # Get the epoch of today's 00:00
    today_start=$(date -d "$(date +%Y-%m-%d)" +%s 2>/dev/null)

    # If busybox date does not support -d, use an alternative
    if [ -z "$today_start" ] || [ "$today_start" = "" ]; then
        local hour min sec
        hour=$(date +%H)
        min=$(date +%M)
        sec=$(date +%S)
        # Use 10# to avoid octal issues
        hour=$((10#$hour + 0))
        min=$((10#$min + 0))
        sec=$((10#$sec + 0))
        today_start=$((now - hour*3600 - min*60 - sec))
    fi

    today_start=$(_to_int "$today_start" "$now")

    reset_today=$((today_start + reset_hour * 3600))

    if [ "$now" -ge "$reset_today" ]; then
        tomorrow_reset=$((reset_today + 86400))
        echo "$tomorrow_reset"
    else
        echo "$reset_today"
    fi
}

# ============================================================================
# Online detection
# ============================================================================

quota_is_online() {
    local target="$1"
    local state
    local ip

    # Check required commands
    command -v ip >/dev/null 2>&1 || return 1

    # MAC format: XX:XX:XX:XX:XX:XX
    if echo "$target" | grep -qE '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$'; then
        # MAC address: reverse-lookup IP from /proc/net/arp (using -F for fixed-string matching)
        ip=$(grep -iF "$target" /proc/net/arp 2>/dev/null | awk '{print $1}' | head -1)
        if [ -n "$ip" ]; then
            quota_is_online "$ip" && return 0
        fi
        return 1
    fi

    # IPv4 format
    if echo "$target" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'; then
        state=$(ip neigh show "$target" 2>/dev/null | awk '{print $NF}')
        case "$state" in
            REACHABLE|STALE|DELAY|PROBE)
                return 0
                ;;
        esac
        return 1
    fi

    return 1
}

# ============================================================================
# Traffic accounting (nftables)
# ============================================================================

# Return the nftables family for a single target: ip, ip6 or inet
quota_target_family() {
    local target="$1"

    # MAC format (use inet family so routed IPv4/IPv6 traffic is counted)
    if echo "$target" | grep -qE '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$'; then
        echo "inet"
        return 0
    fi
    # IPv6 format
    if echo "$target" | grep -qE '^[0-9A-Fa-f:]+$' && echo "$target" | grep -q ':'; then
        echo "ip6"
        return 0
    fi
    # Single IPv4
    if echo "$target" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'; then
        echo "ip"
        return 0
    fi
    return 1
}

# Build a safe nftables object name from a device uid
quota_traffic_counter_name() {
    local uid="$1"
    local safe
    safe=$(printf '%s' "$uid" | tr -c 'A-Za-z0-9_' '_')
    echo "tc_q_${safe}"
}

# Convert threshold in KB/min into bytes for the given interval in seconds
quota_threshold_to_bytes() {
    local threshold_kb="$1"
    local interval="${2:-60}"
    local bytes

    threshold_kb=$(_to_int "$threshold_kb" 32)
    [ "$threshold_kb" -lt 1 ] && threshold_kb=32
    interval=$(_to_int "$interval" 60)
    [ "$interval" -lt 1 ] && interval=60
    bytes=$((threshold_kb * 1024 * interval / 60))
    [ "$bytes" -lt 1 ] && bytes=1
    echo "$bytes"
}

# Store last interval traffic usage (normalized to KB/min) for UI status
# Parameters: uid bytes interval_seconds threshold_kb
quota_update_traffic_stats() {
    local uid="$1"
    local bytes="$2"
    local interval="$3"
    local threshold_kb="$4"
    local bytes_per_min
    local usage_kb
    local over

    bytes=$(_to_int "$bytes" 0)
    interval=$(_to_int "$interval" 60)
    [ "$interval" -lt 1 ] && interval=60
    threshold_kb=$(_to_int "$threshold_kb" 32)
    [ "$threshold_kb" -lt 1 ] && threshold_kb=32

    if [ "$interval" = "60" ]; then
        bytes_per_min=$bytes
    else
        bytes_per_min=$(( (bytes / interval) * 60 + ((bytes % interval) * 60) / interval ))
    fi
    usage_kb=$(( (bytes_per_min + 512) / 1024 ))
    over=0
    if [ "$bytes_per_min" -gt "$((threshold_kb * 1024))" ]; then
        over=1
    fi

    quota_set "$uid" "last_usage_kb" "$usage_kb"
    quota_set "$uid" "last_usage_over" "$over"
}

# Delete all traffic accounting tables
quota_traffic_flush() {
    command -v nft >/dev/null 2>&1 || return 0
    nft delete table ip timecontrol_quota 2>/dev/null || true
    nft delete table ip6 timecontrol_quota 2>/dev/null || true
    nft delete table inet timecontrol_quota 2>/dev/null || true
    nft delete table bridge timecontrol_quota 2>/dev/null || true
    return 0
}

# Create a counter and two forward rules for one device
quota_traffic_add() {
    local uid="$1"
    local target="$2"
    local family
    local cname
    local saddr
    local daddr

    command -v nft >/dev/null 2>&1 || return 1
    family=$(quota_target_family "$target") || return 1
    cname=$(quota_traffic_counter_name "$uid")
    [ -n "$cname" ] || return 1

    case "$family" in
        ip)
            saddr="ip saddr"
            daddr="ip daddr"
            ;;
        ip6)
            saddr="ip6 saddr"
            daddr="ip6 daddr"
            ;;
        inet)
            saddr="ether saddr"
            daddr="ether daddr"
            target=$(printf '%s' "$target" | tr '[:upper:]' '[:lower:]')
            ;;
    esac

    nft add table "$family" timecontrol_quota 2>/dev/null || true
    if ! nft list chain "$family" timecontrol_quota forward >/dev/null 2>&1; then
        nft add chain "$family" timecontrol_quota forward "{ type filter hook forward priority 100; policy accept; }" 2>/dev/null || return 1
    fi
    nft add counter "$family" timecontrol_quota "$cname" 2>/dev/null || true
    nft add rule "$family" timecontrol_quota forward "$saddr" "$target" counter name "$cname" 2>/dev/null || return 1
    nft add rule "$family" timecontrol_quota forward "$daddr" "$target" counter name "$cname" 2>/dev/null || return 1
    return 0
}

# Read forwarded bytes for a device counter.
# Returns 0 with 0 bytes if accounting is not initialized yet.
# Returns 1 if nftables is unavailable or the target is unsupported.
quota_traffic_read() {
    local uid="$1"
    local target="$2"
    local family
    local cname
    local out
    local bytes

    command -v nft >/dev/null 2>&1 || return 1
    family=$(quota_target_family "$target") || return 1
    cname=$(quota_traffic_counter_name "$uid")

    if ! nft list table "$family" timecontrol_quota >/dev/null 2>&1; then
        echo 0
        return 0
    fi
    out=$(nft list counter "$family" timecontrol_quota "$cname" 2>/dev/null) || {
        echo 0
        return 0
    }
    bytes=$(printf '%s' "$out" | tr '\n' ' ' | sed -n 's/.*bytes \([0-9][0-9]*\).*/\1/p' | head -1)
    echo "${bytes:-0}"
    return 0
}

# ============================================================================
# Format validation
# ============================================================================

quota_is_single_target() {
    local target="$1"

    # CIDR
    echo "$target" | grep -q '/' && return 1
    # IP range
    echo "$target" | grep -q '-' && return 1
    # Multiple values
    echo "$target" | grep -qE '[, ]' && return 1

    # Single IPv4
    echo "$target" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' && return 0
    # Single MAC
    echo "$target" | grep -qE '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$' && return 0

    return 1
}

# ============================================================================
# GC cleanup (rebuild using jshn, no jsonfilter dependency)
# ============================================================================

quota_gc() {
    local valid_uids="$1"
    local existing_uids
    local uid
    local found
    local valid
    local has_orphan=0

    # Temporarily store valid device data
    local dev_data=""

    {
        json_select "devices" || return 0
        json_get_keys existing_uids

        # Check for orphan entries and collect valid device data
        for uid in $existing_uids; do
            found=0
            for valid in $valid_uids; do
                if [ "$uid" = "$valid" ]; then
                    found=1
                    break
                fi
            done

            if [ "$found" = "0" ]; then
                has_orphan=1
            else
                # Collect valid device data
                if json_select "$uid"; then
                    local target used_seconds last_check online last_usage_kb last_usage_over
                    json_get_var target "target"
                    json_get_var used_seconds "used_seconds"
                    json_get_var last_check "last_check"
                    json_get_var online "online"
                    json_get_var last_usage_kb "last_usage_kb"
                    json_get_var last_usage_over "last_usage_over"
                    dev_data="$dev_data $uid|$target|$used_seconds|$last_check|$online|$last_usage_kb|$last_usage_over"
                    json_select ..
                fi
            fi
        done

        json_select ..
    } 2>/dev/null

    # If there are orphan entries, rebuild the devices object
    if [ "$has_orphan" = "1" ]; then
        local version next_reset
        version=$(_to_int "$(quota_get_global "version")" 1)
        next_reset=$(_to_int "$(quota_get_global "next_reset_epoch")" 0)

        # Re-initialize
        json_init
        json_add_int "version" "$version"
        json_add_int "next_reset_epoch" "$next_reset"
        json_add_object "devices"

        # Restore valid devices
        for entry in $dev_data; do
            [ -z "$entry" ] && continue
            local uid target used_seconds last_check online last_usage_kb last_usage_over
            uid=$(echo "$entry" | cut -d'|' -f1)
            target=$(echo "$entry" | cut -d'|' -f2)
            used_seconds=$(_to_int "$(echo "$entry" | cut -d'|' -f3)" 0)
            last_check=$(_to_int "$(echo "$entry" | cut -d'|' -f4)" 0)
            online=$(_to_int "$(echo "$entry" | cut -d'|' -f5)" 0)
            last_usage_kb=$(_to_int "$(echo "$entry" | cut -d'|' -f6)" 0)
            last_usage_over=$(_to_int "$(echo "$entry" | cut -d'|' -f7)" 0)

            json_add_object "$uid"
            json_add_string "target" "$target"
            json_add_int "used_seconds" "$used_seconds"
            json_add_int "last_check" "$last_check"
            json_add_int "online" "$online"
            json_add_int "last_usage_kb" "$last_usage_kb"
            json_add_int "last_usage_over" "$last_usage_over"
            json_close_object
        done

        json_close_object
        quota_mark_dirty
    fi
}

# Initialize a device quota record
quota_init_device() {
    local uid="$1"
    local target="$2"
    local now

    now=$(date +%s)
    now=$(_to_int "$now" 0)

    quota_set "$uid" "target" "$target"
    quota_set "$uid" "used_seconds" 0
    quota_set "$uid" "last_check" "$now"
    quota_set "$uid" "online" 0
    quota_set "$uid" "last_usage_kb" 0
    quota_set "$uid" "last_usage_over" 0
}

# Ensure the device quota record exists (do not reset existing usage)
# Parameters: uid target now
# Create if the device does not exist; otherwise update only target
quota_ensure_device() {
    local uid="$1"
    local target="$2"
    local now="$3"
    local existing_target
    local existing_used
    local existing_usage

    now=$(_to_int "$now" 0)

    # Check whether the device already exists
    existing_used=$(quota_get "$uid" "used_seconds")

    if [ -z "$existing_used" ]; then
        # Device does not exist; initialize it
        quota_set "$uid" "target" "$target"
        quota_set "$uid" "used_seconds" 0
        quota_set "$uid" "last_check" "$now"
        quota_set "$uid" "online" 0
        quota_set "$uid" "last_usage_kb" 0
        quota_set "$uid" "last_usage_over" 0
    else
        # Device exists; update only target (MAC may change)
        existing_target=$(quota_get "$uid" "target")
        if [ "$existing_target" != "$target" ]; then
            quota_set "$uid" "target" "$target"
        fi
        existing_usage=$(quota_get "$uid" "last_usage_kb")
        if [ -z "$existing_usage" ]; then
            quota_set "$uid" "last_usage_kb" 0
            quota_set "$uid" "last_usage_over" 0
        fi
    fi
}

# Get remaining seconds for the device
quota_get_remaining() {
    local uid="$1"
    local quota_minutes="$2"
    local used_seconds
    local quota_seconds
    local remaining

    quota_minutes=$(_to_int "$quota_minutes" 0)
    used_seconds=$(_to_int "$(quota_get "$uid" "used_seconds")" 0)
    quota_seconds=$((quota_minutes * 60))
    remaining=$((quota_seconds - used_seconds))

    echo "$remaining"
}

# Format seconds into a human-readable string
quota_format_time() {
    local seconds="$1"
    local hours
    local mins
    local secs

    seconds=$(_to_int "$seconds" 0)

    if [ "$seconds" -le 0 ]; then
        echo "0m"
        return
    fi

    hours=$((seconds / 3600))
    mins=$(((seconds % 3600) / 60))
    secs=$((seconds % 60))

    if [ "$hours" -gt 0 ]; then
        echo "${hours}h ${mins}m"
    elif [ "$mins" -gt 0 ]; then
        echo "${mins}m ${secs}s"
    else
        echo "${secs}s"
    fi
}
