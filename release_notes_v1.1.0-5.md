# ClientManager v1.1.0-5 正式发布说明

本版本为 **MediaTek MT7981B (Cudy TR3000 v1 / ImmortalWrt 24.10 ARM64)** 与 **MediaTek MT7621 (京东云一代 RE-SP-01B / OpenWrt 22.03 MIPS)** 双硬件架构、双内核版本通用的客户端管理插件正式发布版本。

---

## 核心更新与修复说明

### 1. 全面适配 MediaTek MT7981B & Cudy TR3000 v1 (ImmortalWrt 24.10)
- **双驱动无线动态自适应**：
  - 自动扫描网桥 `/sys/class/net/br-lan/brif/*` 下的网络接口，检测 `/wireless` 或 `/phy80211` 属性；
  - 完美识别 MediaTek 闭源 `mtwifi` 驱动接口（`ra0` 2.4G / `rax0` 5G）与标准开源 `mac80211` 接口（`wlan0` / `wlan1`），彻底消除了原版写死 `wlan*` 导致的 Wi-Fi 关联列表为空缺陷；
  - 优先通过 `/usr/bin/iwinfo <iface> assoclist` 读取无线客户端关联表与信号强度，未安装时自动安全回退至 `iw dev <iface> station dump`。

### 2. 桥接转发数据库 (Bridge FDB) 端口级识别与四态连接分类
- **消除全量设备误标 WIRED 缺陷**：
  - 调用 `bridge fdb show` 解析局域网设备的实际网桥物理接入端口（如 `eth1`、`lan1`、`ra0`、`rax0` 等）；
  - 将原版粗暴的二元（无线/有线）判断重构为四态连接模型：
    - **Wi-Fi**（蓝色徽章）：活跃关联于本机无线 AP（`ra0`、`rax0`、`wlan0`、`wlan1`）；
    - **Wired**（深灰徽章）：通过物理交换机/以太网口直连（`eth1`、`lan1`..`lan4` 等）；
    - **LAN**（青色徽章）：连接于下游非托管交换机或级联子网桥；
    - **未知 / Unknown**（浅灰徽章）：未在 FDB 中捕获到活跃端口的休眠或历史设备，彻底杜绝离线无线设备被误显示为 Wired。

### 3. 彻底修复 Linux 6.6 邻居表 iproute2 正则截断导致的「全量设备离线」
- **Linux 6.6 内核输出兼容**：
  - 在 Linux 6.6 / iproute2 较新版本中，`ip neigh show` 包含尾部追踪信息（如 `ref 1 used 0/0/0 probes 1 REACHABLE`）；
  - 旧版正则表达式截取了第 5 列，误将 `"ref"` 视作邻居状态，导致所有在线设备被判定为离线；
  - 本次更新升级正则为捕获末尾大写状态词（`REACHABLE`、`DELAY`、`PROBE`），精准识别真实邻居状态。
- **消除 ARP 状态循环依赖**：
  - 移除原版中 `flags == "0x2"` 必须预先满足 `is_wifi or online` 的死循环判断，改为多信号交叉仲裁（活跃 Wi-Fi 终端 180s 保护、邻居状态有效、ARP 解析有效且 FDB 端口存在），彻底恢复在线状态实时判定。

### 4. 修复 GitHub Actions 架构错误与自动化构建流水线
- 彻底移除 `.github/workflows/build.yml` 中残留的写死版本 `1.0.0-1` 与错误架构 `aarch64_cortex-a53`；
- CI 改为直接调用规范化构建脚本 `python3 scripts/build_ipk.py`，确保 Release 自动产出的始终是标准架构无关的通用包（`Architecture: all`）并自动附带 `.sha256` 校验文件。

### 5. 完整保持与旧京东云 RE-SP-01B (MT7621 / OpenWrt 22.03) 的向下兼容
- 完整保留 MT7621 的标准 `mac80211` / `iw dev` 查询路径与 Linux 5.10 邻居表解析逻辑；
- 完整保留选择性 PPE Flow Offloading 硬件加速排除机制（QoS 排除集合与千兆线速直通）；
- 完整保留 tc HTB 分层令牌桶整形与看门狗自愈进程；
- 完整保留单进程 in-memory awk 极速流量采集（实测仅 0.17 秒，CPU 消耗 < 1%）；
- 完整保留 64 位大流量防溢出支持、四列可点击表头排序与随机 MAC 辅助品牌推测。

---

## 归档产物校验 (Release Artifacts)

| 文件名 | SHA256 校验和 | 大小 | 架构 |
| :--- | :--- | :--- | :--- |
| `luci-app-clientmanager_1.1.0-5_all.ipk` | `99a153aea005c9d503587dde2c5f67db2064d7ef212affd7b8d56cab1ed34fe0` | 38,867 Bytes | `all` |
| `luci-app-clientmanager_1.1.0-5_all.ipk.sha256` | `3918bb9adb67908ed75180e2dbb778da476f7dc0a9182b4a8031d8b6f9515589` | 106 Bytes | `all` |
