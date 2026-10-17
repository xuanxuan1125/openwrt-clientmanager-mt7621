# luci-app-clientmanager (MT7621 & OpenWrt 22.03 Lua LuCI 定制版)

[![License: Apache-2.0](https://img.shields.io/badge/License-Apache%202.0-blue.svg)](LICENSE)
[![Target: OpenWrt 22.03](https://img.shields.io/badge/OpenWrt-22.03.0--rc5-green.svg)]()
[![Arch: all](https://img.shields.io/badge/Architecture-all-orange.svg)]()
[![Visibility: Private](https://img.shields.io/badge/Security-Private%20Only-red.svg)]()

本仓库为专为 **京东云一代 (JDCloud RE-SP-01B, MediaTek MT7621)** 路由器及 **OpenWrt 22.03.0-rc5 (传统 Lua LuCI 架构 + Argon 主题)** 定制优化的客户端管理插件。

---

> [!CAUTION]
> **私有仓库声明与安全警告 (Strictly Private)**
> 
> 本工程在控制器（`luasrc/controller/clientmanager.lua`）及底层防火墙拦截脚本（`root/usr/libexec/clientmanager-block.sh`、`root/usr/libexec/clientmanager-watchdog.sh`）中内置了**防误锁死硬编码保护机制**，包含了专用的管理员内网 IP、管理网卡 MAC 地址以及光猫/模组管理 IP。
> 
> **严禁将本仓库设为 Public 公开仓库！必须始终保持为 GitHub Private 私有仓库！**

---

## 一、上游溯源与版本基线

- **上游项目**: [zhete/luci-app-clientmanager](https://github.com/zhete/luci-app-clientmanager)
- **基线 Commit**: `62a3e06cfd5aba41b912efab91fa0b5c39f6436c`
- **定制版本号**: `1.1.0-1-mt7621`
- **适配系统**: ggwzs 定制 OpenWrt 22.03.0-rc5 (Linux Kernel 5.10.127)
- **LuCI 架构**: 传统 Lua 模板架构 (`.htm` 渲染，非 ucode `.ut`)

---

## 二、定制修复与核心改进

1. **上下行流量计数器彻底解耦**:
   - 上游在 `clientmanager-traffic.sh` 中对下载和上传使用了同一条 iptables MAC 规则读取计数，导致上传和下载流量相互覆盖、读数失真。
   - 本版本彻底重写为双独立链机制：`CM_DL_<mac>` (目的地址匹配) 与 `CM_UL_<mac>` (源地址匹配)，实现精准独立的 RX/TX 统计。
2. **LuCI 路由与 AJAX 404 修复**:
   - 上游代码中前端模板发出的 XHR 请求为 `/admin/network/clientmanager/api/*`，而控制器实际注册在 `/admin/services/clientmanager`（LuCI「服务」菜单），导致全量 AJAX 报 404。
   - 本版本将所有前端模板统一收敛至标准「服务」路由，并在 Lua 控制器中补充了 `/admin/network/` 别名向后兼容。
3. **OpenWrt 原生 IPK 打包规范**:
   - 解决了上游使用 Debian `ar` 归档格式在部分 OpenWrt 上被 opkg 报错 `Malformed package file` 的问题，采用标准 OpenWrt `tar.gz` 封包规范（包含 `./debian-binary`、`./data.tar.gz`、`./control.tar.gz`）。
4. **LF 换行符严格规范化**:
   - 修复了上游 Shell 脚本包含 Windows CRLF 换行符导致在 OpenWrt Busybox 下报 `\r: not found` 执行异常的问题，全量强制为 Unix LF。
5. **管理端防死锁硬编码白名单**:
   - 核心阻断逻辑加入管理员设备硬保护，防止手抖或异常规则将当前管理 PC 及网关阻断。
6. **OUI 厂商数据库补充**:
   - 针对 MT7621 常见外接及常用网卡，在 `oui.txt` 中补齐了 `A0-36-BC Realtek` 等厂商识别条目。
7. **中文本地化集成**:
   - 包含完整的 Chinese translation (`po/zh-cn/clientmanager.po`) 并通过纯 Python 编译器预生成 `.lmo` 二进制，开箱即用。

---

## 三、目录结构

```text
luci-app-clientmanager/
├── Makefile                                # OpenWrt SDK 编译配置文件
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

### 1. 使用预构建 IPK 安装（推荐）

将 `dist/` 中的 IPK 上传至路由器并安装：

```bash
scp dist/luci-app-clientmanager_1.1.0-1_all.ipk root@192.168.6.1:/tmp/
ssh root@192.168.6.1
opkg install /tmp/luci-app-clientmanager_1.1.0-1_all.ipk
```

安装完成后，在浏览器访问路由器管理页面的 **「服务」->「客户端管理」** 即可。

### 2. 完整卸载

如需卸载，直接执行 opkg 卸载即可，已编写完整的 `postrm` 清理脚本自动释放 iptables 链与缓存：

```bash
opkg remove luci-app-clientmanager
```

---

## 六、归档产物校验

| 文件名 | SHA256 校验和 | 大小 |
| :--- | :--- | :--- |
| `luci-app-clientmanager_1.1.0-1_all.ipk` | `a6d171f523492608e14d45867a9c6a7084a1e745ea0a8522361d06b489771a62` | 26,191 Bytes |
