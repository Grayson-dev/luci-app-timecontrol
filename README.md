# luci-app-timecontrol

OpenWrt internet time control plugin - a tool for managing device internet access time based on NFT (nftables).

> This project is forked from [TimouL/luci-app-timecontrol](https://github.com/TimouL/luci-app-timecontrol), which is based on [sirpdboy/luci-app-timecontrol](https://github.com/sirpdboy/luci-app-timecontrol).

## Features

### Original Features
- Internet time control based on NFT (nftables)
- Block device internet access by time period
- Configure control rules by day of the week
- Real-time log display
- Strong control + immediate disconnection

### New Features in Fork (v4.x)

#### Daily Internet Quota
- Set a daily internet time limit (in minutes) for each device
- Display remaining time in real time
- Automatically block when the quota is exhausted
- Automatically reset at midnight every day

#### Traffic Thresholds & Live Usage (v4.0.4+)
- Configurable per-device internet traffic threshold (KB/min, default 32)
- Quota is consumed only for unblocked traffic above the threshold
- Real-time `Last usage (KB/min)` display with red/green threshold highlighting

#### Mobile Optimization (v4.0.3+)
- Compact two-row card layout
- Edit all fields in a modal dialog
- Quick weekday selection (Everyday / Workday / Weekend)
- One-click rule deletion

#### Other Improvements
- Real-time display of blocking status
- Backend synchronization of quota status
- Multiple bug fixes

## Build

```bash
# Prepare OpenWrt
git clone -b openwrt-24.10 https://github.com/openwrt/openwrt.git
# git clone https://github.com/openwrt/openwrt.git
cd openwrt

# Add feeds
echo "src-git timecontrol https://github.com/Grayson-dev/luci-app-timecontrol" >> feeds.conf.default

# Update and install feeds
./scripts/feeds update -a
./scripts/feeds install -a

# Configure and build
make menuconfig  # LuCI -> Applications -> luci-app-timecontrol
make package/luci-app-timecontrol/compile V=s

# RESULT:
# ./bin/packages/<arch>/timecontrol/...
```

## Screenshots

### Desktop
![Desktop interface](./doc/timecontrol1.png)

### Mobile (v4.0.3+)
![Mobile card view](./doc/timecontrol2.png)

## System Requirements

- OpenWrt 24.10+ (using nftables)
- Dependencies: `bc`, `nftables`, `bash`, `conntrack`, `flock`

## Version History

| Version | Changes |
|---------|---------|
| v4.0.4  | Added traffic thresholds and live last-minute usage display
| v4.0.3  | Mobile card layout optimization + modal editing
| v4.0.2  | Fixed multiple frontend display and configuration saving issues
| v4.0.1  | Blocking statistics now read actual backend state
| v4.0.0  | Added daily quota feature

## Credits

- Original author: [sirpdboy](https://github.com/sirpdboy)
- Original project: [sirpdboy/luci-app-timecontrol](https://github.com/sirpdboy/luci-app-timecontrol)
- Upstream fork: [TimouL/luci-app-timecontrol](https://github.com/TimouL/luci-app-timecontrol)

## License

Apache-2.0 License
