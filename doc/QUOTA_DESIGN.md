# luci-app-timecontrol Daily Time Quota Feature Design Document

> Version: 1.0.1
> Date: 2026-01-18
> Based on: sirpdboy/luci-app-timecontrol v3.2.1
> Review: Passed Oracle cross-review

## 1. Requirements Overview

On top of the existing time period control, add a **daily total time limit** feature:
- Each device can access the internet for X minutes per day; access is cut off once used up
- Can be enabled at the same time as time period control
- Quota automatically resets across days

## 2. Core Decision Table

| block_period | quota_enabled | quota_exhausted | is_online | should_block | should_count | Description |
|---:|---:|---:|---:|---:|---:|:---|
| 0 | 0 | - | 0 | 0 | 0 | Outside block period; quota disabled; offline, not counted |
| 0 | 0 | - | 1 | 0 | 0 | Outside block period; quota disabled; online but not counted (no quota) |
| 0 | 1 | 0 | 0 | 0 | 0 | Outside block period; quota not exhausted; offline, not counted |
| 0 | 1 | 0 | 1 | 0 | 1 | Outside block period; quota not exhausted; online, allowed and counted |
| 0 | 1 | 1 | - | 1 | 0 | Outside block period; quota exhausted; blocked, not counted |
| 1 | - | - | - | 1 | 0 | Block period takes priority; not counted |

**Key rules**:
- `blocked_by_quota = quota_enabled && quota_exhausted`
- `should_block = block_period || blocked_by_quota`
- `should_count = quota_enabled && (!should_block) && is_online`  *(v1.0.1 fix: only devices with quota enabled are counted)*
- **Quota is not consumed** while blocked

## 3. Configuration Extension

### 3.1 UCI Configuration (`/etc/config/timecontrol`)

```uci
config timecontrol
    option enabled '1'
    option list_type 'blacklist'
    option chain 'input'
    option quota_reset_hour '0'     # Quota reset hour (0-23)

config device
    option uid 'dev_abc123'         # Unique identifier (auto-generated)
    option enable '1'
    option mac '192.168.10.100'
    option timestart '21:00'
    option timeend '07:00'
    option week '0'
    option quota_enabled '0'        # Whether the time limit is enabled
    option quota_minutes '120'      # Available minutes per day
```

### 3.2 Quota State Files

**Runtime state**: `/tmp/timecontrol_quota.json` (updated every minute)

**Persistent state**: `/etc/timecontrol_quota.json` (written infrequently)

```json
{
  "version": 1,
  "next_reset_epoch": 1737244800,
  "devices": {
    "dev_abc123": {
      "target": "192.168.10.100",
      "used_seconds": 2700,
      "last_check": 1737187200,
      "online": 1
    }
  }
}
```

**When state is written to disk**:
- Synchronized to `/etc` every 10 minutes
- When quota is exhausted
- When the service stops
- When the date resets

## 4. Main Loop Pseudocode

```pseudo
init:
  load UCI config
  ensure each device section has uid (stable key)
  load quota_state from file (atomic read)
  next_reset = calculate_next_reset(reset_hour)

loop every 60 seconds:
  now = epoch()

  # Check for quota reset
  if now >= next_reset:
    for each device uid:
      quota_state[uid].used_seconds = 0
      quota_state[uid].last_check = now
      quota_state[uid].online = 0
    atomic_write(quota_state)
    next_reset = calculate_next_reset(reset_hour)

  # Iterate over devices
  for each device in config:
    uid = device.uid
    target = device.target

    block_period = is_in_block_period(device.schedule, now)
    is_online = is_device_online(target)

    quota_enabled = device.quota_enabled
    quota_seconds = device.quota_minutes * 60
    used = quota_state[uid].used_seconds

    quota_exhausted = (used >= quota_seconds)
    blocked_by_quota = quota_enabled && quota_exhausted
    should_block = block_period || blocked_by_quota
    should_count = (!should_block) && is_online

    # Apply block/unblock (single-point decision)
    if should_block:
      apply_block(uid, target)
    else:
      remove_block(uid, target)

    # Timing logic
    if should_count:
      update_quota_usage(uid, now)
    else:
      mark_device_offline(uid)

  atomic_write(quota_state)
  sleep(60)
```

## 5. Online Detection

Use `ip neigh show` to obtain neighbor state:

```bash
is_device_online() {
    local target="$1"
    case "$target" in
        # IPv4/IPv6: query neighbor state directly
        *.*.*|*:*)
            local state=$(ip neigh show "$target" 2>/dev/null | awk '{print $NF}')
            case "$state" in
                REACHABLE|STALE|DELAY|PROBE) return 0 ;;
            esac
            ;;
        # MAC: look up IP from ARP
        *:*:*)
            local ip=$(grep -i "$target" /proc/net/arp | awk '{print $1}' | head -1)
            [ -n "$ip" ] && is_device_online "$ip" && return 0
            ;;
    esac
    return 1
}
```

## 6. Timing Logic

```bash
update_quota_usage() {
    local uid="$1"
    local now="$2"
    
    local was_online=$(quota_get "$uid" "online")
    local last_check=$(quota_get "$uid" "last_check")
    
    # Just transitioned from offline to online; reset the timing start point
    if [ "$was_online" != "1" ]; then
        quota_set "$uid" "last_check" "$now"
        quota_set "$uid" "online" "1"
        return
    fi
    
    # Continuously online; accumulate time (capped at 120 seconds to prevent jumps)
    local delta=$((now - last_check))
    [ $delta -gt 120 ] && delta=120
    [ $delta -lt 0 ] && delta=0
    
    local used=$(quota_get "$uid" "used_seconds")
    quota_set "$uid" "used_seconds" "$((used + delta))"
    quota_set "$uid" "last_check" "$now"
}
```

## 7. Atomic Writes and Concurrency

```bash
# File lock
quota_lock() {
    exec 200>/var/lock/timecontrol_quota.lock
    flock -x 200
}

quota_unlock() {
    flock -u 200
}

# Atomic write (mktemp in the same directory + mv)
quota_write() {
    local content="$1"
    local target="$2"
    local tmp
    tmp="$(mktemp "$(dirname "$target")/.quota.XXXXXX")"
    echo "$content" > "$tmp"
    mv "$tmp" "$target"
}
```

### 7.1 Write Optimization: Write Only When State Changes

To reduce flash write amplification, a **dirty flag + change detection** strategy is used:

```bash
QUOTA_DIRTY=0           # Dirty flag
QUOTA_LAST_HASH=""      # Hash of previous content

# Mark state as changed
quota_mark_dirty() {
    QUOTA_DIRTY=1
}

# Check whether a write is needed
quota_should_write() {
    [ "$QUOTA_DIRTY" -eq 1 ] && return 0
    return 1
}

# Conditional write (only when state changes)
quota_write_if_changed() {
    local target="$1"
    
    # Skip if unchanged
    quota_should_write || return 0
    
    local content
    content=$(quota_serialize)
    
    # Content hash comparison (double safety)
    local new_hash
    new_hash=$(echo "$content" | md5sum | cut -d' ' -f1)
    [ "$new_hash" = "$QUOTA_LAST_HASH" ] && return 0
    
    # Perform the write
    quota_write "$content" "$target"
    QUOTA_LAST_HASH="$new_hash"
    QUOTA_DIRTY=0
}
```

**When `quota_mark_dirty()` is triggered**:
- When `used_seconds` is accumulated
- When the device `online` state changes
- When the quota is reset
- When a device is added for the first time

**Write Strategy**:

| Target File | Write Condition |
|-------------|-----------------|
| `/tmp/timecontrol_quota.json` | Every loop when `QUOTA_DIRTY=1` |
| `/etc/timecontrol_quota.json` | `QUOTA_DIRTY=1` **and** (every 10 minutes / quota exhausted / service stopped / date reset) |

**Expected Results**:
- When all devices are offline: no writes
- When a device is online but quota has not changed (e.g., status checks only): no writes
- Normal use: `/tmp` at most once per minute, `/etc` at most once every 10 minutes

## 8. List of File Changes

| File | Change Type | Description |
|------|-------------|-------------|
| `/etc/config/timecontrol` | Modified | Added quota_reset_hour |
| `/usr/share/timecontrol/quota.sh` | **Added** | Core quota function library |
| `/usr/bin/timecontrolctrl` | Modified | Integrated quota logic, fixed idlist bug |
| `/usr/bin/timecontrol-quota` | **Added** | CLI tool (status/reset/add) |
| `/usr/libexec/timecontrol-status` | **Added** | RPC batch status interface |
| `htdocs/.../timecontrol/basic.js` | Modified | Quota UI elements |
| `po/zh_Hans/timecontrol.po` | Modified | Added translations |

## 9. LuCI Interface Extension

### Global Configuration
- **Quota Reset Hour** (ListValue): 0-23

### New Columns in the Device Rules Table
- **Enable Quota** (Flag)
- **Daily Quota** (Value, minutes)
- **Remaining** (DummyValue, read-only, retrieved via RPC)

### Limitations
- Quota feature supports only a single IP or a single MAC
- Disable quota options for range/CIDR addresses (grayed out in UI)

## 10. Existing Code Fixes

### 10.1 Device Index Parsing Bug

```bash
# Before the fix (could only extract single-digit indices)
idlist=$(... | grep -o '[0-9]')

# After the fix
idlist=$(uci show $NAME | grep "enable='1'" | grep "device" | \
         grep -oE '\[([0-9]+)\]' | grep -oE '[0-9]+')
```

### 10.2 Configuration Hot Reload

Re-read the UCI device list on every loop iteration instead of only once at startup.

## 11. Implementation Steps

1. **Phase 1**: Create the `quota.sh` core library with locking, read/write, and calculation functions
2. **Phase 2**: Modify `timecontrolctrl` to integrate quota check logic
3. **Phase 3**: Create the `timecontrol-quota` CLI tool
4. **Phase 4**: Extend the LuCI interface
5. **Phase 5**: Testing and acceptance

---

*This document was reviewed by Oracle*

---

## Appendix A: Oracle Review Comments and Additional Constraints

### A.1 Technical Boundary Conditions

1. **MAC/IPv6 online detection branch conflict**
   - Issue: In the `case` statement, `*:*` matches both IPv6 and MAC addresses
   - Constraint: The implementation must check MAC first (6 groups of hex), or explicitly limit it to "v1.0 supports only IPv4 + MAC; IPv6 will be supported in a later version"

2. **Backend enforcement for range/CIDR**
   - Constraint: The backend must reject/ignore `quota_enabled`/`quota_minutes` for CIDR, not rely only on UI graying out
   - Implementation: Check the target format in `quota.sh`; skip timing for range/CIDR

3. **State cleanup after device deletion (GC strategy)**
   - Constraint: Prune non-existent uids every time `/etc` is written
   - Implementation: Compare the UCI device list with JSON devices and remove orphan entries

4. **reset_hour and time jumps**
   - Constraint: At startup, if `next_reset_epoch` in the file deviates from the calculated value by >24h, use the recalculated value
   - Avoid getting stuck at the wrong reset point after NTP adjustment/reboot

5. **start == end semantics**
   - Existing convention: `start == end` means all day is matched (24-hour blocking)
   - Constraint: UI wording must make this explicit so users do not mistake it for "0 minutes/invalid"

6. **Flush on service stop**
   - Constraint: init.d stop / trap EXIT must explicitly call `quota_write_if_changed`
   - Avoid losing the final usage increment on kill/restart

7. **Global lock consistency**
   - Constraint: All read/write entry points (main loop, RPC, CLI) must use the same flock lock

### A.2 UI/UX Constraints

1. **Table column optimization**
   - Issue: Adding 3 columns results in 9 columns total, which will surely overflow on mobile
   - Solution:
     - Table displays only: `Enable Quota` (Flag) + `Remaining` (DummyValue)
     - Set `Daily Quota (minutes)` to `modalonly` (edited inside the modal dialog)
   - Column order: Enabled → Comment → IP/MAC → Week+Time → Enable Quota → Remaining

2. **Explanation of the relationship between time periods and quota**
   - Constraint: Add a sentence in the global configuration area or below the table title
   - Suggested wording: "Block periods take priority; quota is not consumed while blocked; quota is deducted only when internet access is allowed and the device is online"

3. **Remaining time display**
   - Refresh rate: 30-60 seconds, consistent with the main loop
   - Format: `1h 20m` (or a localized form such as `1h 20m`)
   - Special states:
     - `< 5 min`: display "About to run out"
     - `= 0`: display "Exhausted (blocked)" in red

4. **Quota exhausted feedback**
   - Add a status label DummyValue (e.g., "Quota exhausted")
   - Validate on save: report an error if quota is enabled but minutes is 0

5. **Accessibility**
   - Graying out must not rely only on color; also set disabled + explanatory text ("Quota is not supported for CIDR/range addresses")
   - Status display: text first, color as an aid (avoid color-blindness issues)

6. **Global configuration enhancements**
   - Show "Next Reset Time" (read-only DummyValue) next to "Quota Reset Hour"
   - Makes it easier for users to verify that the configuration takes effect

7. **Batch reset button**
   - Provide a "Reset All Quotas" button
   - Confirmation step + scope selection (all vs. only devices with quota enabled)
   - Hint: "Only affects quota counters, does not change time period rules"

8. **Immediate validation of IP/MAC input**
   - When CIDR/range is detected, immediately show "Quota will not be available"
