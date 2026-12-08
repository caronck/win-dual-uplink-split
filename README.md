# win-dual-uplink-split

> Windows 双上行按目的分流：**只让指定目标走某张网卡，其余所有流量走默认网卡**，并用防火墙兜底防止流量走错线路。

适合这种场景：笔记本同时连着两条网络——一条是只能访问内网的网络（校园网、实验室内网、公司内网），另一条是日常上网用的网络（手机 USB 共享、随身 Wi-Fi、热点）。你希望访问内网服务器时自动走内网那条，浏览器和代理永远走日常那条。

`A PowerShell toolkit that pins selected destinations to one NIC and keeps every other byte on the default NIC, with persistent firewall rules as a safety net.`

## 它解决什么问题

Windows 默认会给每张能上网的网卡都装一条默认路由，结果是「谁的 metric 小就走谁」。这有两个毛病：

1. **不可控**——你想让代理走手机流量，但系统可能把包发到校园网。
2. **不安全**——手机一拔，普通流量会悄悄切到校园网，而你不会察觉。

这个工具把「按目的选路」变成显式配置：

```
                         ┌───────────────────────────┐
   浏览器 / 代理 ───────▶ │ 默认路由 0.0.0.0/0          │ ──▶ 日常网络 ──▶ 互联网
                         └───────────────────────────┘

                         ┌───────────────────────────┐
   目标服务器 ──────────▶ │ /32 主机路由 × N            │ ──▶ 内网网络 ──▶ 服务器
                         └───────────────────────────┘
```

## 它是怎么做的（三层）

1. **持久防火墙规则**：内网网卡只允许出站到「目标地址 + DHCP 服务器 + 广播」，其它一律 Block。规则用 `PersistentStore` 写入，重启后由防火墙自动加载，不依赖任何脚本跑起来。
2. **内网网卡不允许有默认路由**：给网卡打开 `IgnoreDefaultRoutes`，并删除它已有的默认路由。DHCP 再发默认路由也装不进来。
3. **每个目标一条 `/32` 主机路由**：指向内网网卡的网关。`/32` 是最长前缀，优先级高于任何默认路由。

再配一个 SYSTEM 计划任务，在开机、网络连接、以及每 5 分钟自动重放第 2、3 层——网关变了会自己修正。

失败方向是刻意设计的：**日常网络断了，普通上网会直接中断，而不是悄悄切到内网网络。**

## 要求

- Windows 10 / 11，Windows PowerShell 5.1
- 管理员权限（要改路由和防火墙）
- 两条独立的上网线路
- 内网那条必须是 Wi-Fi（脚本通过「网络配置文件名称」来认它）

## 快速开始

```powershell
git clone https://github.com/<你的用户名>/win-dual-uplink-split.git
cd win-dual-uplink-split

# 1. 建配置
Copy-Item config.example.json config.json
notepad config.json

# 2. 管理员 PowerShell 里安装
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\src\install.ps1

# 3. 验证
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\src\check.ps1
```

`config.json`：

| 字段 | 说明 |
|---|---|
| `splitProfileMatch` | 内网 Wi-Fi 的网络配置文件名，支持通配符，比如 `campus-wifi*` |
| `targets` | 要走内网网卡的目标 IPv4 地址（目前只支持单 IP，不支持网段） |
| `groupName` | 防火墙规则分组名，用来整体删除；改了要重新 `install` |
| `monitorSeconds` | 监控轮询间隔（默认 10） |
| `heartbeatSeconds` | 心跳写盘间隔（默认 60） |
| `tcpPort` | 连通性探测端口（默认 22） |

## 验证

`check.ps1` 会逐项打印并给出「正常 / 异常」：

- 内网网卡上的默认路由是否为 0 条
- 公网出口是否**没有**走内网网卡
- 每个目标是否都走内网网卡
- 防火墙规则是否在场（生效 + 持久）
- 每个目标的端口是否连得通
- 计划任务和监控进程状态

出问题时桌面会弹通知，历史记录在 `logs\`：

| 文件 | 内容 |
|---|---|
| `logs\status.log` | 状态变化 |
| `logs\alerts.log` | 只记异常 |
| `logs\heartbeat.txt` | 心跳，超过 120 秒没更新说明监控停了 |

回查：`src\log.ps1`

## 卸载

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\src\uninstall.ps1
```

会删任务、删规则、删路由、恢复 `IgnoreDefaultRoutes`，然后断网重连一次 Wi-Fi 即可。

**带电脑去别的网络之前一定先跑一次**，否则那张 Wi-Fi 网卡会被规则限制成「除目标外全部阻断」。

## 限制（务必先读）

- 只在 Windows 10/11 + PowerShell 5.1 上测过；脚本提示语是中文。
- **它不隐藏你在内网上的存在**。内网侧仍然能看到你连着它、能看到你和目标地址的通信时间与流量大小。它只保证「其它流量不会从内网这条线路出去」。
- 规则按网卡别名绑定。如果你重命名了那张网卡，规则会失效，需要重新 `install`。
- 目标只支持单个 IPv4 地址，不支持网段。
- 会改路由表和防火墙，**操作不当会导致断网**，所以必须配合 `uninstall.ps1` 使用。

## 合规

本工具是网络分流工具，不包含任何加密或绕过检测的功能。请自行确认你所在网络（学校、公司）的使用条款允许这种做法。

## 目录结构

```
src/common.ps1      共享函数：读配置、找网卡、写日志
src/apply.ps1       核心：防火墙 + 路由（幂等）
src/install.ps1     应用一次 + 注册任务
src/uninstall.ps1   全部撤销
src/check.ps1       只读状态报告
src/monitor.ps1     常驻监控 + 桌面通知
src/log.ps1         回查历史
src/probe.ps1       一次性探测每类流量实际走哪张网卡
docs/how-it-works.md 原理解释
```

## License

MIT
