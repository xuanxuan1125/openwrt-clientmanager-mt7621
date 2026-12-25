# SoftBank Air6 CPE 流量统计交接

2026-12-25 在 Air6 上完成 SSH 升级和双向传输验收。实机安装包为 [luci-app-clientmanager-1.1.0-r6.apk](../dist/luci-app-clientmanager-1.1.0-r6.apk)，管理入口为 LuCI → 服务 → 客户端管理 → 流量统计。

## 实机接法与适用范围

| 项目 | 验收环境 |
| --- | --- |
| CPE | SoftBank Air6，板型 `mediatek,evb6990_cpe_mt7990_emmc` |
| 固件 | OpenWrt SNAPSHOT `t830-main-port7-d09134f6edef`，Linux 6.18.55，APK 3.0.5 |
| 流量路径 | 测试电脑 → Cudy TR3000 → Air6 的 `eth1` → 蜂窝 WAN |
| 识别结果 | Cudy 是该端口唯一学到的客户端 MAC，统计源为 `air6_port:eth1` |

这条记录统计整个 Cudy 上联，包括 Cudy 本身及其下游设备的流量。Air6 以太网口上的局域网通信、管理流量和协议开销也计入。若接入交换机后同一端口出现多个客户端 MAC，插件回退到逐设备转发规则，硬件加速流量仍可能少计。直连 Wi-Fi 和共享有线口未做定量验收。

## 漏计原因与修复位置

旧版使用 Netfilter 转发规则统计有线设备。硬件 NAT 加速后，已卸载的数据包绕过这些规则。旧版下载 4 MiB 时只记到 141,032 字节，上传 2 MiB 时只记到 304,655 字节。

- [Air6 网口采样](../root/usr/libexec/clientmanager-air6-ports.sh)核对板型、`br-lan` 成员、网线连接状态和转发表，对只学到一个单播客户端 MAC 的 `eth0` 或 `eth1` 读取网卡字节数。网口 TX 对应客户端下载，RX 对应客户端上传。
- [累计采集](../root/usr/libexec/clientmanager-traffic.sh)将累计值、原始读数和计数器标识一起写入 `/etc/clientmanager/traffic.db`。升级首次使用端口计数时先保存基线，以后累加差值。计数器标识包含端口、启动 ID、接口索引和链路状态变化次数。已保留的旧版累计值从升级时继续增长，升级前的漏计量无法追补。
- [LuCI 控制器](../luasrc/controller/clientmanager.lua)为实时速率读取同一组网口计数。服务默认每 60 秒更新一次累计值，实时速率需要两次相同来源的采样。

## 双向验收记录

测试电脑通过 Cudy 向公网测速端点发起 IPv4 HTTPS 请求，两次均返回 HTTP 200。每次传输前后主动采集一次，通过 LuCI 的 `api/traffic` 读取同一设备累计值。另在每次采集前后读取 `ethtool -S eth1`，用首尾读数给出该测量窗口内驱动增量的上下界。

| 方向 | 应用层传输量（字节） | LuCI 同方向增量（字节） | 网卡驱动同期增量范围（字节） |
| --- | ---: | ---: | ---: |
| 下载 | 8,388,608 | 8,890,034 | 8,877,964–8,938,449 |
| 上传 | 4,194,304 | 4,444,928 | 4,420,982–4,452,219 |

两个方向均落在驱动读数范围内，比应用层传输量高约 6%。连接关闭后的额外采样也落在同期网口范围内。重启插件服务后，下一轮自动采样新增下载 18,242,233 字节、上传 963,384 字节，两项均与对应硬件读数的差值一致。此次重启对象为插件服务；整机重启和 IPv6 公网传输另待实测。

## 升级与复验

1. 在维护电脑下载本目录对应版本的 [APK](../dist/luci-app-clientmanager-1.1.0-r6.apk) 和 [SHA-256 校验文件](../dist/luci-app-clientmanager-1.1.0-r6.apk.sha256)。实测包摘要为 `06729c37f8ce0754132272d0a3fb6e7eb72553dc536b7a59525015262a455b8c`。
2. 在 CPE 上备份配置和计数。用 SCP 将备份复制到维护电脑，妥善保存；CPE 的 `/tmp` 会在重启时清空。

   ```sh
   umask 077
   flock /var/run/clientmanager_collect.lock tar -czf /tmp/clientmanager-before-r6.tgz -C / etc/config/clientmanager etc/clientmanager
   ```

3. 将 APK 和校验文件上传至 CPE 的 `/tmp`，在 CPE 上执行以下命令。包为本仓库构建的未签名 APK；这次离线安装使用固件中已有的依赖。

   ```sh
   cd /tmp
   sha256sum -c luci-app-clientmanager-1.1.0-r6.apk.sha256 &&
     apk --no-network --repositories-file /dev/null --allow-untrusted add ./luci-app-clientmanager-1.1.0-r6.apk
   /etc/init.d/clientmanager status
   /usr/libexec/clientmanager-air6-ports.sh
   ```

4. 先确认脚本输出的 MAC 对应待测客户端、来源包含 `air6_port:eth1`（接在另一口时为 `eth0`）。在传输前后各执行一次以下命令，并刷新 LuCI 统计页。对照该设备累计下载和上传两列的**差值**，并记录同一时间段的驱动计数。

   ```sh
   ethtool -S eth1 | grep -E '^[[:space:]]+(rx|tx)_bytes:'
   /usr/libexec/clientmanager-traffic.sh collect
   /usr/libexec/clientmanager-traffic.sh stats json
   ethtool -S eth1 | grep -E '^[[:space:]]+(rx|tx)_bytes:'
   ```

   脚本无输出时，先核对 `cat /tmp/sysinfo/board_name`、`bridge fdb show br br-lan` 和 `cat /sys/class/net/eth1/carrier`。当前实现按二层转发表判断归属，端口至少要学到一个活跃客户端。

## 构建与回退

在仓库根目录用 Python 3 构建。IPK 对应修订号 `1.1.0-6`，转换后的 APK 版本为 `1.1.0-r6`。构建器会写入打包时间，新构建的摘要可以与实测归档不同。

```sh
python3 scripts/build_ipk.py
python3 scripts/build_apk.py dist/luci-app-clientmanager_1.1.0-6_all.ipk
```

如需回退，在维护电脑执行 `python3 scripts/build_apk.py dist/luci-app-clientmanager_1.1.0-5_all.ipk`，将生成的 r5 APK 和升级前的备份上传至 CPE 的 `/tmp`。先导出需要保留的 r6 统计记录，并对 r5 包执行安装模拟：

```sh
apk --no-network --repositories-file /dev/null --allow-untrusted add --simulate /tmp/luci-app-clientmanager-1.1.0-r5.apk
```

确认模拟结果仅降级本插件后，停止 `clientmanager` 服务，执行上面的安装命令并移除 `--simulate`，再用 `tar -xzf /tmp/clientmanager-before-r6.tgz -C /` 恢复同一时间点的配置、数据库和基线，最后执行 `/etc/init.d/clientmanager start`。恢复快照会让统计回到备份时刻。此次实机验收保留 r6，未执行降级。
