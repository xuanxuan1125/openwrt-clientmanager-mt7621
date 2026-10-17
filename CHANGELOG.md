# Changelog

All notable changes to `luci-app-clientmanager` for the MT7621 / OpenWrt 22.03 Lua LuCI environment will be documented in this file.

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
