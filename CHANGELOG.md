# Changelog

All notable changes to `luci-app-clientmanager` for the MT7621 & MT7981B / OpenWrt & ImmortalWrt environments will be documented in this file.

## [1.1.0-7]

- Read router and gateway addresses from the running network. Resolve the LuCI request peer through the LAN neighbor table for blocking, scheduling and rate-limit checks.
- Keep persistent management MAC addresses in local UCI settings. Exclude these devices from blocking and shaping, and allow them in whitelist mode.
- Retire older packages containing site-specific addresses and publish new IPK and APK builds.

## [1.1.0-6] - 2026-12-25 (SoftBank Air6 wired traffic accounting)

- Use the physical LAN port counters on the Air6 when the bridge learns a single client MAC on that port. Both cumulative traffic and live rates include hardware-forwarded bytes.
- Preserve prior totals when switching counter sources. Store the counter identity and baseline with the totals so a port change or service restart does not replay previous traffic.
- Package the IPK as an APK for the Air6 SNAPSHOT firmware. See the [Air6 handoff](docs/AIR6_HANDOFF.md) for the tested package, measured upload and download, limitations, and rollback procedure.

## [1.1.0-5] - 2026-11-01 (MT7981B / Cudy TR3000 Compatibility, mtwifi Support & Online/Conn-Type Fixes)

### Added
- **MediaTek MT7981B & Cudy TR3000 v1 Full Compatibility**:
  - Added native support for ImmortalWrt 24.10 running Linux 6.6 on ARM64 (`aarch64`).
  - Implemented dual-driver wireless discovery: dynamically scans `/sys/class/net/br-lan/brif/*` for `/wireless` or `/phy80211` attributes to detect MediaTek proprietary `mtwifi` AP interfaces (`ra0`, `rax0`) alongside standard `mac80211` interfaces (`wlan0`, `wlan1`).
  - Added universal station extraction via `/usr/bin/iwinfo <wlan> assoclist` with fallback to `iw dev <wlan> station dump`.
- **Bridge Forwarding Database (FDB) Port Inspection & Four-State Connection Classification**:
  - Integrated `bridge fdb show` to accurately determine client ingress ports across bridge members.
  - Upgraded frontend and backend to a four-state connection model:
    - `Wi-Fi` (blue badge): Active clients associated with local wireless APs (`ra0`, `rax0`, `wlan*`).
    - `Wired` (dark gray badge): Active clients connected via physical switch/Ethernet ports (`eth1`, `lan*`).
    - `LAN` (cyan badge): Clients connected via downstream unmanaged switches or secondary bridges.
    - `未知 / Unknown` (light gray badge): Inactive or historical clients lacking active bridge forwarding entries (prevents false "Wired" classification).
- **CI / GitHub Actions Universal Architecture Hardening**:
  - Fixed `.github/workflows/build.yml` to eliminate legacy hardcoded `aarch64_cortex-a53` architecture and outdated `1.0.0-1` version.
  - Configured CI to directly execute canonical `scripts/build_ipk.py`, ensuring universal `all` architecture packages with SHA256 verification on tag releases.

### Fixed
- **Linux 6.6 Neighbor Table Trailing Parsing Truncation**:
  - Fixed regular expression in `clientmanager.lua` and awk in `clientmanager-traffic.sh` where trailing tracking statistics (e.g. `ref 1 used 0/0/0 probes 1 REACHABLE`) in iproute2 caused the state to be mistakenly captured as `"ref"`, resulting in all active devices being misidentified as offline.
  - Regex now targets the final uppercase state token (`REACHABLE`, `DELAY`, `PROBE`).
- **Circular Dependency in ARP Online State Determination**:
  - Removed circular condition where ARP `0x2`/`0x6` required `is_wifi` or `online` to already be true.
  - Online status is now determined via multi-signal consensus: active wireless station ($< 180\,\text{s}$), active neighbor state, or valid ARP resolution correlated with bridge FDB presence.
- **Eliminated False "All Wired" Fallback in Overview Template**:
  - Replaced binary `if is_wifi` template logic in `overview.htm` with explicit four-state badge rendering, preventing wireless clients from being mislabeled as Wired when Wi-Fi station queries return empty.

### Retained & Verified
- **Full Backward Compatibility with JDCloud RE-SP-01B (MT7621 / OpenWrt 22.03)**:
  - Preserved standard `mac80211` / `iw dev` query paths.
  - Preserved Linux 5.10 neighbor table parsing.
  - Preserved selective PPE flow offload bypass and tc HTB QoS rate limiting.
  - Preserved zero-fork in-memory awk traffic collection (execution time $\le 0.20\,\text{s}$).
  - Preserved 64-bit safe realtime bandwidth calculation, multi-column click-to-sort, and heuristic brand inference.

## [1.1.0-4] - 2026-10-20 (Realtime Speed Fixes, Column Sorting, Vendor Detection & LF Hardening)

### Fixed
- **32-bit MIPS Lua Integer Overflow in Realtime Counter**:
  - Replaced `string.format("%d", ...)` with `string.format("%.0f", ...)` across `luasrc/controller/clientmanager.lua` when emitting byte counters. In 32-bit MIPS Lua 5.1, numbers exceeding 2.147 GiB ($2^{31} - 1$) caused `integer expected, got number` fatal runtime errors and HTTP 500 crashes.
  - Standardized state parsing pattern to `([^|]+)` to safely handle massive double-precision counters and microsecond timestamps.
  - Hardened CSV export counter formatting with `%.0f` to prevent truncation.
- **Microsecond High-Precision Timestamp & Concurrency Defense**:
  - Integrated `nixio.gettimeofday()` for microsecond-accurate time intervals, eliminating integer rounding jitter in `realtime` bandwidth calculations.
  - Enforced concurrency guard ($dt \le 0.05\,\text{s}$) to preserve baseline counters under high-frequency browser polling.
  - Implemented atomic state updates using `.tmp` scratch files and `os.rename()` to prevent zero-byte truncation under concurrent access.
- **IPv6 Netfilter Accounting Rule Parsing**:
  - Relaxed iptables rule regex to support IPv6 lines where the `opt` column is omitted, restoring download byte counting for IPv6 connections.
- **CRLF Lexical Syntax Error in LuCI C Template Parser**:
  - Enforced Linux `LF` line endings across all `.htm`, `.lua`, `.sh` files to eliminate the LuCI `unfinished string near '"'` crash caused by carriage returns inside string literals.

### Added
- **Multi-Column Click-to-Sort on Overview Table**:
  - Enabled interactive sorting on Realtime Download, Realtime Upload, Total Download, and Total Upload columns.
  - Supports toggling between descending (`↓`) and ascending (`↑`) orders, defaulting to descending upon column switch.
  - Sorts by raw numerical values (Bytes/s and Bytes) rather than formatted display strings.
  - Preserves table sorting order dynamically during 3-second auto-refresh cycles without DOM teardown or losing button event bindings.
  - Stable sort preserves order for devices with identical rates.
- **Heuristic Vendor Brand Detection for Randomized MAC Addresses**:
  - Added heuristic recognition for randomized MAC addresses based on unambiguous device hostname prefixes (e.g., `Xiaomi-13` → 小米, `Redmi` → 小米 Redmi, `HONOR` → 荣耀, `iPhone` → 苹果).
  - Included a native tooltip clarifying that brand inference is based on device name heuristics rather than hardware OUI verification.
  - Retained strict OUI database lookups for standard (non-randomized) MAC addresses.
- **Repository-Wide LF Line Ending Protection (`.gitattributes`)**:
  - Added repository-level `.gitattributes` enforcing `eol=lf` for `.lua`, `.htm`, `.sh`, `.js`, `.css`, `.py`, `.po`, and `.json`.

## [1.1.0-3] - 2026-10-20 (Zero-Fork Architecture & CPU Load Elimination)

### Optimized & Performance
- **Zero-Fork Kernel/Awk Architecture (`clientmanager-traffic.sh`)**:
  - Completely eliminated the severe "fork storm" (previously generating 2,500+ child process forks per 60-second cycle via nested ash subshells, `grep`, `awk`, `cut`, `sed`).
  - Switched table joins and traffic delta math to single-pass in-memory processing in BusyBox C-level `awk`.
  - Cut single `collect` execution time from **25.2 seconds** down to **0.64 seconds** (**97.5% reduction**).
  - Reduced system average load from **4.92** to **< 0.9** and restored CPU idle to **90% ~ 96%**.
- **Rule Presence Caching & 0-Fork Maintenance**:
  - Dumps `CLIENTMGR_ACCT` rules once per cycle and checks MAC/IP existence entirely within memory.
  - Generates and applies Netfilter/ip6tables accounting rules strictly for newly detected clients, completely eliminating redundant `iptables -C` / `iptables -A` calls during steady-state runs.
- **64-bit Cumulative Precision Safeguard**:
  - Configured `CONVFMT = "%.0f"` and `OFMT = "%.0f"` across all awk parsers to prevent 32-bit signed integer overflow (`2147483647` truncation) on high-traffic devices with multi-gigabyte or terabyte cumulative counters.
- **Concurrency & Overlap Lock**:
  - Implemented non-blocking file locking (`flock -n`) via `/var/run/clientmanager_collect.lock` to guarantee strict single-instance execution under all watchdog or LuCI trigger conditions.

## [1.1.0-2] - 2026-10-17 (Chinese Encoding & LMO Compiler Fix)

### Fixed
- **PO-to-LMO Compiler Double UTF-8 Decoding**:
  - Fixed erroneous `encode('utf-8').decode('unicode_escape')` sequence in `scripts/convert_po.py` that corrupted multi-byte UTF-8 Chinese characters into Latin-1 Mojibake.
  - Implemented safe C-escape parser (`unescape_po`) for standard escape sequences (`\n`, `\t`, `\r`, `\"`, `\\`), strictly preserving multi-byte UTF-8 character integrity.
  - Recompiled `po/zh-cn/clientmanager.zh-cn.lmo` with clean 140 entries (4,700 bytes), fully restoring proper Chinese rendering across all LuCI templates (Access Control, Settings, Statistics, and Overview).

## [1.1.0-1] - 2026-10-17 (QoS Speed Limit & Selective Flow Offload Release)

### Added
- **Selective Flow Offload Bypass (MT7621 PPE Compatible)**:
  - Implemented dynamic Netfilter/nftables exclusion sets (`qos_exclude_v4` and `qos_exclude_v6`) in `inet fw4 forward` chain.
  - Automatically intercepts and redirects connections of rate-limited targets into standard Linux networking stack, while non-limited LAN devices continue to enjoy MT7621 ASIC PPE hardware line-rate forwarding.
- **Bi-Directional tc HTB Traffic Shaping**:
  - **Download Shaping**: Attached root HTB qdisc to `br-lan` with a default 1000 Mbps line-rate class for unshaped/LAN traffic; dynamic per-device HTB classes matching IPv4 destination via `cls_u32` and IPv6 via `cls_fw`.
  - **Upload Shaping**: Attached root HTB qdisc to `wan` with default 1000 Mbps line-rate class; per-device HTB classes matched via pre-NAT Netfilter marks (`0x10`..`0x99`) in mangle PREROUTING chain.
- **Multi-Device Dynamic Allocation**:
  - Supports arbitrary numbers of concurrent rate-limited clients with dedicated ClassIDs (`1:10`..`1:99`) and marks (`0x10`..`0x99`).
  - Supports independent download and upload limit configurations per client.
- **Self-Healing Watchdog & Firewall Include Integration**:
  - `clientmanager-firewall.sh` automatically restores QoS queues and exclusion sets upon `fw4 reload` or firewall restart.
  - Periodic background watchdog invokes `healthcheck` to detect and repair dropped queue or offload bypass rules without user intervention.
- **LuCI Web UI QoS Management (Three-State Model)**:
  - Clearly differentiates `ACTIVE` (QoS active, PPE bypassed), `SAVED_ONLY` (saved in UCI, inactive), and `DISABLED` states with color badges.
  - Provides quick "修改限速" (Edit), "启用限速" (Enable), "取消限速" (Cancel), and "清除" (Clear) action buttons.
  - Backward compatibility: Legacy v1.0.0 saved limit entries remain strictly inactive (`SAVED_ONLY`) by default until explicit manual confirmation.

## [1.0.0-1] - 2026-10-17 (Official Production Release)

### Added
- **Unified Production Version Baseline**:
  - Unified all project metadata, Makefile, package control, build scripts, documentation, and installation targets to official **`1.0.0-1`** (Release tag `v1.0.0`).
- **Connection Type Transparency & Architectural Disclosures**:
  - Added visual connection badges (`Wi-Fi` vs `Wired`) in LuCI Overview table.
  - Added technical disclosure footnotes in UI clarifying MT7621 hardware PPE flow acceleration vs Netfilter audit capabilities.

### Fixed & Improved
- **Separation of Measurement Data Sources**:
  - Completely decoupled Wi-Fi hardware driver statistics (`mac80211/mt76`) from wired Ethernet Netfilter accounting, eliminating the flawed `max()` comparison across incompatible network layers (L2 airframe vs L3 routed packets).
- **Embedded BusyBox Shell & Tool Compatibility**:
  - Replaced unsupported POSIX character classes (`[:lower:]` / `[:upper:]`) with standard ranges (`a-z` / `A-Z`) across all backend shell scripts (`clientmanager-traffic.sh`, `clientmanager-block.sh`, `clientmanager-speedlimit.sh`, `clientmanager-watchdog.sh`), fixing case mismatches that caused Wi-Fi station lookups to fail on BusyBox `tr`.
  - Replaced non-standard `toupper()` in BusyBox `awk` station parser with pipeline `tr a-z A-Z`.
- **Lua Pattern Pipe-Delimiter Fix**:
  - Fixed pipe-delimited regex pattern matching in Lua controller (`[^|]+` instead of greedy `%S+`), restoring accurate parsing of cumulative database counters and connection events.
- **Monotonic Cumulative Traffic Deltas**:
  - Implemented monotonic delta tracking (`.prev_counters`) for cumulative traffic. Reconnecting devices or driver counter resets will never inject synthetic spikes or backward jumps into `traffic.db`.
- **Full IPv6 Privacy Temporary Address Coverage**:
  - Switched IPv6 upload accounting to MAC-based matching (`ip6tables -m mac --mac-source <MAC>`), guaranteeing 100% accounting of all RFC 4941 privacy extension temporary IPv6 addresses generated by modern OSes.
  - Dynamically detects and accounts for all concurrent global IPv6 unicast addresses (`2xxx`/`3xxx`) on download.
- **Dynamic Wireless Interface Discovery**:
  - Replaced hardcoded `wlan0/wlan1` with dynamic runtime discovery via `iw dev`.
- **Pruning of Orphan Accounting Rules**:
  - Added rule pruning in `cleanup_old_data()` to garbage collect stale iptables/ip6tables chains for expired devices.
- **Hardware Acceleration (PPE) & TC Rate-Limiting Compatibility Analysis**:
  - Completed formal architecture investigation verifying that MediaTek MT7621's ASIC PPE hardware offload engine bypasses Linux `tc` queues; confirmed that maintaining safe-mode protection without clobbering production `br-lan` root qdisc is the correct production policy.

## [1.1.0-2-mt7621] - 2026-10-17

### Fixed
- **WAN & Upstream Gateway Auto-Exclusion**:
  - Dynamically queries network topology (`ubus`, `ip route`, bridge ports) and filters out WAN devices (WAN interfaces, gateways and local addresses) across controller, traffic collector, watchdog, and UI overview.
- **MAC-based Identity Deduplication & APIPA (169.254.x.x) Normalization**:
  - Unified multi-IP records per physical device (e.g., dual-stack IPv4/IPv6, a mobile device with both a link-local address and a DHCP lease).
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
- **Management Host Protection**:
  - Added management host and gateway protection to the firewall and LuCI controller.
- **Python-based Build Automation**:
  - Created `scripts/build_ipk.py` to build compliant OpenWrt `.ipk` packages anywhere without requiring the full OpenWrt SDK or buildroot.
  - Created `scripts/convert_po.py` to compile gettext `.po` files directly into LuCI binary `.lmo` files using pure Python.
- **Compiled Chinese Translation**:
  - Precompiled and bundled `po/zh-cn/clientmanager.zh-cn.lmo` (140 translation entries) directly into `/usr/lib/lua/luci/i18n/`.
