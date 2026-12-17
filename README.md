# luci-app-timecontrol

[![GitHub release](https://img.shields.io/github/v/release/TimouL/luci-app-timecontrol)](https://github.com/TimouL/luci-app-timecontrol/releases)
[![GitHub license](https://img.shields.io/github/license/TimouL/luci-app-timecontrol)](https://github.com/TimouL/luci-app-timecontrol/blob/main/LICENSE)

OpenWrt internet time control plugin - a tool for managing device internet access time based on NFT (nftables).

> This project is forked from [sirpdboy/luci-app-timecontrol](https://github.com/sirpdboy/luci-app-timecontrol), adding daily quota management and other new features on top of the original version.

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

#### Mobile Optimization (v4.0.3+)
- Compact two-row card layout
- Edit all fields in a modal dialog
- Quick weekday selection (Everyday / Workday / Weekend)
- One-click rule deletion

#### Other Improvements
- Real-time display of blocking status
- Backend synchronization of quota status
- Multiple bug fixes

## Installation

### Method 1: Install via opkg Repository (Recommended)

```bash
# 1. Add the public key (only needed the first time)
wget -O /tmp/timecontrol.pub https://timoul.github.io/luci-app-timecontrol/key-build.pub
opkg-key add /tmp/timecontrol.pub

# 2. Add the software repository
echo "src/gz timecontrol https://timoul.github.io/luci-app-timecontrol" >> /etc/opkg/customfeeds.conf

# 3. Update and install
opkg update
opkg install luci-app-timecontrol luci-i18n-timecontrol-zh-cn
```

### Method 2: Manual Download and Install

Download the latest ipk file from the [Releases](https://github.com/TimouL/luci-app-timecontrol/releases) page, then:

```bash
opkg install luci-app-timecontrol_*.ipk
opkg install luci-i18n-timecontrol-zh-cn_*.ipk
```

### Method 3: Build and Install

```bash
# Add feeds
echo "src-git timecontrol https://github.com/TimouL/luci-app-timecontrol" >> feeds.conf.default

# Update and install
./scripts/feeds update timecontrol
./scripts/feeds install luci-app-timecontrol

# Build
make menuconfig  # LuCI -> Applications -> luci-app-timecontrol
make package/luci-app-timecontrol/compile V=s
```

## Updating

If installed via the opkg repository:

```bash
opkg update
opkg upgrade luci-app-timecontrol luci-i18n-timecontrol-zh-cn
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
| v4.0.3 | Mobile card layout optimization + modal editing |
| v4.0.2 | Fixed multiple frontend display and configuration saving issues |
| v4.0.1 | Blocking statistics now read actual backend state |
| v4.0.0 | Added daily quota feature |

## Credits

- Original author: [sirpdboy](https://github.com/sirpdboy)
- Original project: [sirpdboy/luci-app-timecontrol](https://github.com/sirpdboy/luci-app-timecontrol)

## License

Apache-2.0 License
