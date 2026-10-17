# luci-app-clientmanager (MT7621 & OpenWrt 22.03 Lua LuCI 正式版)

[![License: Apache-2.0](https://img.shields.io/badge/License-Apache%202.0-blue.svg)](LICENSE)
[![Target: OpenWrt 22.03](https://img.shields.io/badge/OpenWrt-22.03.0--rc5-green.svg)]()
[![Arch: all](https://img.shields.io/badge/Architecture-all-orange.svg)]()
[![Version: 1.0.0-1](https://img.shields.io/badge/Version-1.0.0--1-brightgreen.svg)]()
[![Visibility: Private](https://img.shields.io/badge/Security-Private%20Only-red.svg)]()

本仓库为专为 **京东云一代 (JDCloud RE-SP-01B, MediaTek MT7621)** 路由器及 **OpenWrt 22.03.0-rc5 (传统 Lua LuCI 架构 + Argon 主题)** 定制优化的客户端管理插件正式版。

---

> [!CAUTION]
> **私有仓库声明与安全警告 (Strictly Private)**
> 
> 本工程在控制器（`luasrc/controller/clientmanager.lua`）及底层防火墙拦截脚本（`root/usr/libexec/clientmanager-block.sh`、`root/usr/libexec/clientmanager-watchdog.sh`）中内置了**防误锁死硬编码保护机制**，包含了专用的管理员内网 IP、管理网卡 MAC 地址以及光猫/模组管理 IP。
> 
> **严禁将本仓库设为 Public 公开仓库！必须始终保持为 GitHub Private 私有仓库！**

---

## 一、项目基线与版本规范

- **上游溯源**: 基于 [zhete/luci-app-clientmanager](https://github.com/zhete/luci-app-clientmanager) (`62a3e06`) 深度适配与修复
- **正式版本**: `1.0.0`
- **软件包修订号**: `1`
- **完整 IPK 版本**: `1.0.0-1`
- **适配系统**: ggwzs 定制 OpenWrt 22.03.0-rc5 (Linux Kernel 5.10.127, mipsel_24kc)
- **LuCI 架构**: 传统 Lua 模板架构 (`.htm` 渲染，非 ucode `.ut`)
- **硬件加速兼容性**: 完美兼容 MT7621 PPE 硬件流量加速与 `nft_flow_offload`，保持千兆生产网络拓扑稳定

---

## 二、核心特性与修复记录

1. **WAN 与上游网关自动过滤排除**:
   - 动态识别网络拓扑与上游网关（`192.168.8.1`、`192.168.8.111`、`wan` 接口、路由器本机 IP），在控制器、流量采集与看门狗端全面屏蔽，杜绝 WAN 设备误报为内网在线终端。
2. **基于 MAC 唯一性去重与链路本地 (169.254.x.x) 规范化**:
   - 彻底解决移动终端因 DHCP 租约与链路本地探测广播产生多行重复记录的问题，优先绑定主 LAN 子网 IP，避免流量计数被覆盖。
3. **免疫 Flow Offloading 的硬件驱动级实时测速**:
   - 针对 MT7621 软硬件流量加速 (PPE / `nft_flow_offload`) 绕过 Netfilter `FORWARD` 链导致实时网速恒为 `0 B/s` 的问题，直连 Wi-Fi 芯片底层驱动硬件计数器（`iw dev <wlan> station dump`），并结合 IPv4/IPv6 Netfilter 链在 RAM 中毫秒级差分计算，实现超低延迟、真实网速呈现且零 Flash 磨损。
4. **有线与无线数据源分离与单调累计计量**:
   - 严格分离 Wi-Fi 芯片硬件计数器与有线以太网 Netfilter 计数器，彻底废除不合理的 `max()` 比较逻辑。
   - 采用纯单调增量累加（Monotonic Deltas）写入数据库，设备重连或离线不会出现负数或虚假突发峰值。
5. **完整覆盖 IPv6 隐私临时地址**:
   - 在 `ip6tables` 中上行方向通过 MAC 地址匹配（`-m mac --mac-source`），全量覆盖终端生成的 RFC 4941 隐私扩展临时 IPv6 地址；下行方向匹配设备的所有活跃全局 IPv6 单播地址。
6. **安全模式限速状态透明化与网络拓扑保护**:
   - 严格分离“配置保存”与“内核生效”。由于 MT7621 开启硬件 PPE 加速且生产 `br-lan` 未配置 IFB 虚拟队列，不擅自修改生产网桥根 qdisc，在界面以明确黄色标签展示“已保存 (未生效 - 保护模式)”。
7. **LuCI 路由与 AJAX 404 彻底修复**:
   - 统一收敛至标准「服务」路由，并在 Lua 控制器中补充了 `/admin/network/` 别名向后兼容。
8. **原生 OpenWrt IPK 打包规范**:
   - 采用标准 OpenWrt `tar.gz` 封包规范（包含 `./debian-binary`、`./data.tar.gz`、`./control.tar.gz`）。
9. **管理端防死锁硬编码白名单**:
   - 核心阻断逻辑加入管理员设备硬保护，防止误阻断当前管理 PC 及网关。
10. **中文本地化集成**:
    - 包含完整的 Chinese translation 并预生成 `.lmo` 二进制，开箱即用。

---

## 三、目录结构

```text
luci-app-clientmanager/
├── Makefile                                # OpenWrt SDK 编译配置文件 (1.0.0-1)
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
│       │   ├── clientmanager-firewall.sh   # 防火墙链路处理
│       │   ├── clientmanager-speedlimit.sh # 限速与 tc 调度
│       │   ├── clientmanager-traffic.sh    # 流量统计与 iptables 计数
│       │   └── clientmanager-watchdog.sh   # 状态监控守望进程
│       └── share/
│           ├── clientmanager/oui.txt       # IEEE MAC 厂商数据库
│           └── rpcd/acl.d/                 # rpcd ACL 权限配置
├── po/                                     # 多语言翻译目录
│   └── zh-cn/
│       ├── clientmanager.po                # 简体中文源码
│       └── clientmanager.zh-cn.lmo         # 预编译 LuCI 字典
├── scripts/                                # 本地独立自动化工具
│   ├── build_ipk.py                        # 跨平台纯 Python IPK 打包脚本
│   └── convert_po.py                       # 纯 Python PO -> LMO 编译器
└── dist/                                   # 归档发布产物
    ├── luci-app-clientmanager_1.0.0-1_all.ipk
    └── luci-app-clientmanager_1.0.0-1_all.ipk.sha256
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

### 1. 使用预构建 IPK 安装

将 `dist/` 中的 IPK 上传至路由器并安装：

```bash
scp dist/luci-app-clientmanager_1.0.0-1_all.ipk root@192.168.6.1:/tmp/
ssh root@192.168.6.1
opkg install /tmp/luci-app-clientmanager_1.0.0-1_all.ipk
```

安装完成后，在浏览器访问路由器管理页面的 **「服务」->「客户端管理」** 即可。

### 2. 平滑升级或替换

若路由器已安装测试版本，建议先卸载旧包再安装正式版本，配置自动平滑迁移：

```bash
# 备份配置与数据库（可选）
tar -czf /tmp/cm_backup.tar.gz /etc/config/clientmanager /etc/clientmanager/ 2>/dev/null

# 卸载旧版并安装正式版
opkg remove luci-app-clientmanager
opkg install /tmp/luci-app-clientmanager_1.0.0-1_all.ipk

# 清理 LuCI 缓存
rm -f /tmp/luci-indexcache && rm -rf /tmp/luci-modulecache/*
/etc/init.d/clientmanager restart
```

---

## 六、归档产物校验 (Release Artifacts)

| 文件名 | SHA256 校验和 | 大小 |
| :--- | :--- | :--- |
| `luci-app-clientmanager_1.0.0-1_all.ipk` | `914e0a801c3d9af2dbb1a19440de5f9fcd557865ffb064a4567b3dfe0557808b` | 31,146 Bytes |
| `luci-app-clientmanager_1.0.0-1_all.ipk.sha256` | `f851f6fa79a6feda04d99d6f2374b4a6e66fa7e7e06b986b73efa53763509b21` | 106 Bytes |
