# Changelog

All notable changes to `luci-app-clientmanager` for the MT7621 / OpenWrt 22.03 Lua LuCI environment will be documented in this file.

## [1.1.0-2-mt7621] - 2026-10-17

### Fixed
- **WAN & Upstream Gateway Auto-Exclusion**:
  - Dynamically queries network topology (`ubus`, `ip route`, bridge ports) and filters out WAN devices (`wan`, `192.168.8.1`, `192.168.8.111`, `192.168.6.1`, `127.0.0.1`) across controller, traffic collector, watchdog, and UI overview.
- **MAC-based Identity Deduplication & APIPA (169.254.x.x) Normalization**:
  - Unified multi-IP records per physical device (e.g., dual-stack IPv4/IPv6, mobile phone link-local `169.254.132.98` alongside DHCP lease `192.168.6.203`).
  - Prioritizes valid LAN subnet addresses and prevents duplicate rows or traffic counters being clobbered by link-local addresses.
- **Flow Offload-Immune Real-Time Speed Monitoring**:
  - Overcame MT7621 PPE hardware offloading and Linux `nft_flow_offload` bypassing Netfilter `FORWARD` chain (which caused real-time speeds to perpetually show `0 B/s`).
  - Seamlessly integrates Wi-Fi driver hardware statistics (`iw dev wlanX station dump` rx/tx bytes) with Netfilter IPv4/IPv6 chains.
  - Switched to millisecond-level RAM differential sampling (`/tmp/.clientmanager_speed_prev`), eliminating flash wear and dropping query latency from 4.0s to <100ms.
- **Accurate Online Status Arbitration & Device Statistics**:
  - Replaced stale ARP cache flag polling with active Wi-Fi association verification (`inactive_time < 60s`) and neighbor state checks (`REACHABLE`/`DELAY`).
  - Added multi-dimensional dashboard overview counters: All Devices, Online, Offline, and Blocked.
- **Safe Mode Speed Limit State Transparency**:
  - Explicitly decoupled saved configuration from active kernel enforcement. Saved limits (such as legacy 2 kbps / 12 kbps) are displayed as `Saved (Inactive)` with tooltip explanations in both Overview and Access Control pages.
  - Strictly preserves `br-lan` root qdisc, preventing production network disruption.
- **Dual-Stack IPv6 Accounting & High-Performance Single-Pass Dump**:
  - Added IPv6 global unicast (`2xxx`/`3xxx`) `ip6tables` accounting chains.
  - Eliminated high-latency per-device command forks, slashing batch traffic collection time on MIPS architecture from 4.0s to under 100ms.

## [1.1.0-1-mt7621] - 2026-10-17

### Baseline
- Forked/Derived from upstream repository `https://github.com/zhete/luci-app-clientmanager` at commit `62a3e06cfd5aba41b912efab91fa0b5c39f6436c`.

### Fixed
- **Traffic Counter Decoupling**:
  - Fixed severe bug in upstream `clientmanager-traffic.sh` where both upload and download counters queried the identical MAC rule `CM_ACCT_<mac>`.
  - Implemented decoupled accounting chains `CM_DL_<mac>` (download/dst) and `CM_UL_<mac>` (upload/src) to accurately isolate and record RX and TX bytes.
- **LuCI Route & AJAX 404 Resolution**:
  - Upstream merge conflict broke route paths: views were issuing XHR requests to `/admin/network/clientmanager/api/*` while the controller registered under `/admin/services/clientmanager`.
  - Standardized all XHR endpoints across `overview.htm`, `control.htm`, and `statistics.htm` to `/admin/services/clientmanager/api/*`.
  - Added backward-compatible route aliases in `clientmanager.lua` to ensure requests to both `admin/services/` and `admin/network/` succeed.
- **Block Script Parameter Parsing**:
  - In `clientmanager-block.sh`, `restore` subcommand previously fell through MAC address validation regex, returning error. Fixed argument handling to support both `restore` and `<MAC> <action>`.
- **Packaging Format Fix**:
  - Replaced Debian-style `ar` archive packaging with native OpenWrt `tar.gz` format containing `./debian-binary`, `./data.tar.gz`, and `./control.tar.gz`, resolving `opkg: Malformed package file` installation failure.
- **CRLF Normalization**:
  - Normalized all Shell scripts and LuCI templates to Unix LF line endings, preventing `\r: not found` interpreter errors on OpenWrt busybox.
- **OUI Vendor Database**:
  - Added missing IEEE OUI prefix `A0-36-BC` (Realtek Semiconductor) to `oui.txt` for local NIC hardware identification.

### Added
- **Management Host Protection (Hardcoded Fail-Safe)**:
  - Whitelisted host MAC `A0:36:BC:D2:36:0F`, management IP `192.168.6.237`, router IP `192.168.6.1`, and CPE modem IP `192.168.8.1` directly in iptables filter chains and Lua controller, ensuring the administrator can never be locked out by accidental blocking or rate-limiting.
- **Python-based Build Automation**:
  - Created `scripts/build_ipk.py` to build compliant OpenWrt `.ipk` packages anywhere without requiring the full OpenWrt SDK or buildroot.
  - Created `scripts/convert_po.py` to compile gettext `.po` files directly into LuCI binary `.lmo` files using pure Python.
- **Compiled Chinese Translation**:
  - Precompiled and bundled `po/zh-cn/clientmanager.zh-cn.lmo` (140 translation entries) directly into `/usr/lib/lua/luci/i18n/`.
