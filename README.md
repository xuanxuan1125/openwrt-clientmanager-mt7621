# luci-app-clientmanager（MT7621、MT7981B 与 SoftBank Air6）

[![License: Apache-2.0](https://img.shields.io/badge/License-Apache%202.0-blue.svg)](LICENSE)
[![Target: OpenWrt 22.03 / 24.10](https://img.shields.io/badge/OpenWrt-22.03%20%7C%2024.10-green.svg)]()
[![Arch: all](https://img.shields.io/badge/Architecture-all-orange.svg)]()
[![Version: 1.1.0-6](https://img.shields.io/badge/Version-1.1.0--6-brightgreen.svg)](docs/AIR6_HANDOFF.md)
[![Visibility: Private](https://img.shields.io/badge/Security-Private%20Only-red.svg)]()

本仓库为专为 **京东云一代 (JDCloud RE-SP-01B, MediaTek MT7621)** 与 **Cudy TR3000 v1 (MediaTek MT7981B, ARM64)** 路由器，深度适配 **OpenWrt 22.03.0-rc5 / ImmortalWrt 24.10** 的客户端管理插件正式版。
架构为通用 `all` 包，包含原生 Lua 控制器、LuCI 视图、高性能流量统计与访问控制模块。

**SoftBank Air6（OpenWrt SNAPSHOT / APK）** 已验证单客户端有线端口的硬件加速流量统计。[下载实测 APK](dist/luci-app-clientmanager-1.1.0-r6.apk) · [交接文档、升级步骤与实测记录](docs/AIR6_HANDOFF.md)

---

> [!CAUTION]
> **私有仓库声明与安全警告 (Strictly Private)**
> 
> 本工程在控制器（`luasrc/controller/clientmanager.lua`）及底层防火墙拦截脚本（`root/usr/libexec/clientmanager-block.sh`、`root/usr/libexec/clientmanager-speedlimit.sh`、`root/usr/libexec/clientmanager-watchdog.sh`）中内置了**防误锁死硬编码保护机制**，包含了专用的管理员内网 IP、管理网卡 MAC 地址以及光猫/模组管理 IP。
> 
> **严禁将本仓库设为 Public 公开仓库！必须始终保持为 GitHub Private 私有仓库！**

---

## 一、项目基线与版本规范

- **上游溯源**: 基于 [zhete/luci-app-clientmanager](https://github.com/zhete/luci-app-clientmanager) (`62a3e06`) 深度适配与修复
- **正式版本**: `1.1.0`
- **软件包修订号**: `6`
- **完整 IPK 版本**: `1.1.0-6`
- **适配硬件与系统**:
  - **平台 1 (旧版)**: JDCloud RE-SP-01B (MediaTek MT7621, OpenWrt 22.03.0-rc5, Linux 5.10, MIPS 小端, mac80211 驱动)
  - **平台 2 (新版)**: Cudy TR3000 v1 (MediaTek MT7981B Filogic 820, ImmortalWrt 24.10, Linux 6.6, ARM64, mtwifi 闭源驱动)
- **LuCI 架构**: 兼容传统 Lua LuCI (`.htm` 模板渲染) 与现代 ucode CGI 模式
- **包架构 (Architecture)**: 纯架构无关通用安装包 (`all`)，零平台限定二进制
- **硬件加速兼容性**: 首创 MT7621 选择性 Flow Offload 硬件卸载排除机制，实现单设备独立 QoS 限速与非限速终端千兆 PPE ASIC 硬件直转完美共存；在 MT7981B 平台维持 Netfilter 与无线芯片硬件计数器高能效审计

---

## 二、核心特性与架构设计

### 1. MT7621 选择性硬件流卸载排除与 tc HTB QoS 整形 (v1.1.0 核心突破)
- **选择性流卸载排除 (Selective Flowtable Bypass)**:
  - MT7621 原生 PPE 硬件加速会将 TCP/UDP 流卸载至 ASIC 芯片，导致标准 Linux `tc` 队列完全失效。
  - ClientManager v1.1.0 在 `table inet fw4 forward` 链的 `flow add @ft` 规则前动态引入 `qos_exclude_v4` 与 `qos_exclude_v6` 动态集合。
  - 被限速终端的双向数据流被精准剥离出硬件流表，进入标准 Linux 网络协议栈接受流量整形；未受限制终端的数据流全速进入 MTK PPE ASIC 芯片执行千兆硬件转发，性能零损耗。
- **全向 tc HTB 分层令牌桶整形**:
  - **下行整形 (br-lan egress)**: 挂载根 HTB 队列，默认类 `1:1` 提供 1000 Mbps 线速直通（保护局域网内网互访与未限速终端）；为每个限速终端动态分配独立子类（`1:10`..`1:99`），通过 `cls_u32` 匹配 IPv4 目的地址，通过 `cls_fw` 匹配 IPv6 目的地址。
  - **上行整形 (wan egress)**: 在 Netfilter `mangle` PREROUTING 阶段为限速终端的原生 IP 标记唯一 fwmark（`0x10`..`0x99`），突破 WAN 出口 SNAT 地址重写屏障，在 WAN 口 HTB 队列按 mark 精确分流整形。
- **多设备动态分配与平滑兼容**:
  - 采用三态限速模型：`ACTIVE`（QoS 生效，PPE 排除）、`SAVED_ONLY`（仅配置保存，不影响内核）、`NONE`（未限速）。
  - 旧版本继承的配置默认维持 `SAVED_ONLY` 保护模式，严禁未经手动确认自动激活。
- **防火墙重载自愈与看门狗巡检**:
  - 注册 `clientmanager-firewall.sh`，在 `fw4 reload` 防火墙重载时自动重建排除集合与 QoS 队列。
  - 后台看门狗进程定期执行 `healthcheck`，确保流卸载排除规则与 tc 队列始终健康。

### 2. 基础监控与控制特性 (继承自 v1.0.0 稳定版)
- **WAN 与上游网关自动过滤排除**:
  - 动态识别网络拓扑与上游网关（`192.168.8.1`、`192.168.8.111`、`wan` 接口、路由器本机 IP），在控制器、流量采集与看门狗端全面屏蔽，杜绝 WAN 设备误报为内网在线终端。
- **基于 MAC 唯一性去重与链路本地 (169.254.x.x) 规范化**:
  - 彻底解决移动终端因 DHCP 租约与链路本地探测广播产生多行重复记录的问题，优先绑定主 LAN 子网 IP。
- **免疫 Flow Offloading 的硬件驱动级实时测速**:
  - 直连 Wi-Fi 芯片底层驱动硬件计数器（`iw dev <wlan> station dump`），并结合 IPv4/IPv6 Netfilter 链在 RAM 中毫秒级差分计算，实现超低延迟、真实网速呈现且零 Flash 磨损。
- **有线与无线数据源分离与单调累计计量**:
  - 严格分离 Wi-Fi 芯片硬件计数器与有线以太网 Netfilter 计数器，采用纯单调增量累加（Monotonic Deltas）写入数据库。
- **完整覆盖 IPv6 隐私临时地址**:
  - 在 `ip6tables` 中上行方向通过 MAC 地址匹配（`-m mac --mac-source`），全量覆盖终端生成的 RFC 4941 隐私扩展临时 IPv6 地址。
- **管理端防死锁硬编码白名单**:
  - 核心阻断与限速逻辑加入管理员设备硬保护，防止误操作导致当前管理 PC 或网关断连。

---

## 三、目录结构

```text
luci-app-clientmanager/
├── Makefile                                # OpenWrt SDK 编译配置文件 (1.1.0-1)
├── LICENSE                                 # Apache-2.0 许可证
├── README.md                               # 本工程说明文档
├── CHANGELOG.md                            # 变更与修复日志
├── .gitattributes                          # 强制 LF 规范与二进制声明
├── .gitignore                              # Git 忽略配置
├── luasrc/                                 # LuCI MVC 源码
│   ├── controller/
│   │   └── clientmanager.lua               # 控制器（API 路由与业务逻辑）
│   ├── model/
│   │   └── cbi/clientmanager/
│   │       └── settings.lua                # UCI 设置模型
│   └── view/clientmanager/                 # LuCI 视图模板
│       ├── control.htm                     # 访问控制页面
│       ├── overview.htm                    # 设备概览页面
│       └── statistics.htm                  # 流量统计页面
├── root/                                   # 系统根文件部署目录
│   ├── etc/
│   │   ├── config/clientmanager            # UCI 默认配置
│   │   ├── init.d/clientmanager            # procd 后台守护服务
│   │   └── uci-defaults/luci-clientmanager # 安装默认配置初始化
│   └── usr/
│       ├── libexec/                        # 底层服务执行脚本
│       │   ├── clientmanager-block.sh      # 设备阻断与恢复
│       │   ├── clientmanager-firewall.sh   # 防火墙链路处理与 QoS 自愈钩子
│       │   ├── clientmanager-speedlimit.sh # QoS 限速引擎与选择性硬件卸载排除
│       │   ├── clientmanager-traffic.sh    # 流量统计与 iptables 计数
│       │   └── clientmanager-watchdog.sh   # 状态监控与 QoS 健康巡检进程
│       └── share/
│           ├── clientmanager/oui.txt       # IEEE MAC 厂商数据库
│           └── rpcd/acl.d/                 # rpcd ACL 权限配置
├── po/                                     # 多语言翻译目录
│   └── zh-cn/
│       ├── clientmanager.po                # 简体中文源码
│       └── clientmanager.zh-cn.lmo         # 预编译 LuCI 字典
├── scripts/                                # 本地独立自动化工具
│   ├── build_ipk.py                        # 跨平台纯 Python IPK 打包脚本 (1.1.0-1)
│   └── convert_po.py                       # 纯 Python PO -> LMO 编译器
└── dist/                                   # 归档发布产物
    ├── luci-app-clientmanager_1.1.0-1_all.ipk
    └── luci-app-clientmanager_1.1.0-1_all.ipk.sha256
```

---

## 四、构建与打包

本工程提供无需 OpenWrt 交叉编译链的纯 Python 自动化构建脚本，任何安装了 Python 3 的环境均可直接执行：

```bash
# 1. (可选) 重新编译中文语言包
python scripts/convert_po.py po/zh-cn/clientmanager.po po/zh-cn/clientmanager.zh-cn.lmo

# 2. 打包生成符合 OpenWrt 规范的 IPK
python scripts/build_ipk.py
```

打包产物将自动输出到 `dist/` 目录。

---

## 五、安装与部署

Air6 使用 APK，见[升级与复验](docs/AIR6_HANDOFF.md#升级与复验)。以下 IPK 命令适用于使用 opkg 的设备。

### 1. 使用预构建 IPK 安装或升级

将 `dist/` 中的 IPK 上传至路由器并安装：

```bash
scp dist/luci-app-clientmanager_1.1.0-6_all.ipk root@192.168.6.1:/tmp/
ssh root@192.168.6.1
opkg install /tmp/luci-app-clientmanager_1.1.0-6_all.ipk
```

安装完成后，在浏览器访问路由器管理页面的 **「服务」->「客户端管理」** 即可。

### 2. 平滑升级与服务重启

```bash
# 升级安装
opkg install --force-reinstall /tmp/luci-app-clientmanager_1.1.0-6_all.ipk

# 清理 LuCI 缓存并重启服务
rm -f /tmp/luci-indexcache && rm -rf /tmp/luci-modulecache/*
/etc/init.d/clientmanager restart
```

---

## 六、归档产物校验 (Release Artifacts)

| 文件名 | SHA256 校验和 | 大小 |
| :--- | :--- | :--- |
| `luci-app-clientmanager-1.1.0-r6.apk` | `06729c37f8ce0754132272d0a3fb6e7eb72553dc536b7a59525015262a455b8c` | 41,186 Bytes |
| `luci-app-clientmanager_1.1.0-6_all.ipk` | `9cad8ca970449ed599afffb57093169f2e73372871b3d88db5f9a01e1efbe89e` | 40,257 Bytes |
| `luci-app-clientmanager_1.1.0-5_all.ipk` | `af351d8f7379f73439dad3978e077e92b269539d7d429fcee5eeb19d24cbb950` | 39,430 Bytes |
| `luci-app-clientmanager_1.1.0-5_all.ipk.sha256` | `ec87c2923ce2b088be25b9ca5689ff793ed952aba38d73154fecc41d4f6be286` | 105 Bytes |
| `luci-app-clientmanager_1.1.0-4_all.ipk` | `2e4dd10040c9603878d3da50c71a47254f9d089047faf88d65681a0baa2f5288` | 37,126 Bytes |
| `luci-app-clientmanager_1.1.0-4_all.ipk.sha256` | `5be8838959135a3564294dbce7d0e21cf301070f3c0f67510aec52aae4a1627a` | 105 Bytes |
| `luci-app-clientmanager_1.1.0-3_all.ipk` | `20b0f019ddd569c3607d950c853f39cb7d6c49af44e88992171e8e49e18bed20` | 35,242 Bytes |
| `luci-app-clientmanager_1.1.0-3_all.ipk.sha256` | `b621dde567ee10f6251e87e668741a953020c09ee27001c621df8559ebbcbd91` | 106 Bytes |
| `luci-app-clientmanager_1.1.0-2_all.ipk` | `cdc9e0df73518a080ef2360038e3563552d00ad75dbf6ceb19eab4cd491f7ed3` | 34,550 Bytes |
| `luci-app-clientmanager_1.1.0-2_all.ipk.sha256` | `e4afbba47e65541a4f0b184c125fe8c88889a4eaa2e88e57c53855aec412d024` | 106 Bytes |
| `luci-app-clientmanager_1.1.0-1_all.ipk` | `29ed232d1fbd036e942b414cdc5c4c3777d8fd1f150d5a890c9e1fa34b36c285` | 34,769 Bytes |

