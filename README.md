# 校园网分流器 · 只让指定 IP 走校园网

> 挂代理的时候，不想让校园网看到你在上什么网。
> 连实验室服务器的时候，又不想每次手动切 Wi-Fi。

Windows 双上行按目的分流：**指定的几个 IP 走校园网 / 内网，其余所有流量走另一个网卡**，并用持久防火墙规则兜底，保证不会悄悄走错线路。

```
                         ┌───────────────────────────┐
   浏览器 / 代理 ───────▶ │ 默认路由 0.0.0.0/0          │ ──▶ 热点 / 随身 Wi-Fi ──▶ 互联网
                         └───────────────────────────┘

                         ┌───────────────────────────┐
   内网服务器   ────────▶ │ /32 主机路由 × N            │ ──▶ 校园网 / 内网 ──▶ 服务器
                         └───────────────────────────┘
```

## 这个工具解决什么问题

笔记本同时连着两条网络时——一条是只能访问内网的（校园网、实验室内网、公司内网），另一条是日常上网用的（手机热点、随身 Wi-Fi、USB 网络共享）——Windows 会让两条线路**抢默认路由**，结果是：

- 你连服务器要手动切 Wi-Fi，用完还得切回来；
- 你挂着代理上网，流量却可能从校园网出去，被看得一清二楚；
- 手机热点一断，普通流量会**悄悄切回校园网**，而你根本不会察觉。

这个工具把「按目的选路」变成一次配置，之后你照常用 SSH、照常上网，不用再切来切去。

## 谁需要它

- 宿舍或实验室里，**只有校园网能连内网服务器**，但你平时想用手机流量上网
- 挂着代理 / 梯子，**不想让校园网看到你在访问什么**
- 每次连服务器都要手动切 Wi-Fi，切完还要切回来，**烦**
- 用手机 USB 网络共享或随身 Wi-Fi 当日常出口，想让它成为**唯一**出口
- 担心热点掉线后，Windows 把普通流量**偷偷切回校园网**

如果你只是偶尔连一次服务器，手动切 Wi-Fi 更简单；如果你每天都要在两条网络之间来回切，这个工具就是为你写的。

## 它是怎么做的（三层）

1. **持久防火墙规则**：内网网卡只允许出站到「目标地址 + DHCP 服务器 + 广播」，其它一律 Block。规则写进 `PersistentStore`，重启后由防火墙自动加载，不依赖任何脚本跑起来。
2. **内网网卡不允许有默认路由**：打开 `IgnoreDefaultRoutes` 并删除已有默认路由，DHCP 再发默认路由也装不进来。
3. **每个目标一条 `/32` 主机路由**：指向内网网卡的网关。`/32` 是最长前缀，优先级高于任何默认路由。

再配一个 SYSTEM 计划任务，在开机、网络连接、以及每 5 分钟自动重放第 2、3 层——网关变了会自己修正。

**失败方向是刻意设计的：日常网络断了，普通上网会直接中断，而不是悄悄切到内网网络。** 宁可断，不可漏。

## 为什么不用别的办法

| 办法 | 问题 |
|---|---|
| 调网卡 metric | 只是“优先级低”，不是“不允许”。另一张网卡掉线时流量照样会切过去，而且你不会察觉 |
| 每次手动切 Wi-Fi | 能用，但一天切五次就受不了，而且切换期间 SSH 会断 |
| 虚拟机 / 容器隔离 | 重，而且绕不开宿主机的路由表 |
| 改 hosts / 代理规则 | 只对支持代理的程序有效，SSH、数据库客户端、Docker 都不认 |

## 要求

- Windows 10 / 11，Windows PowerShell 5.1
- 管理员权限（要改路由和防火墙）
- 两条独立的上网线路
- 内网那条必须是 Wi-Fi（脚本按「网络配置文件名称」认它）

## 部署（三种方式，任选一种）

### 方式 1 · 双击跑（最简单，不用命令行）

1. 页面上点 **Code → Download ZIP**，解压到任意目录
2. 双击 **`deploy.cmd`**
3. 第一次运行会生成 `config.json` 并打开记事本，改两处后保存：
   - `splitProfileMatch`：内网 Wi-Fi 的「网络配置名」
   - `targets`：要走内网那张网卡的服务器 IP
4. 再双击一次 `deploy.cmd`，UAC 弹窗点「是」，装完自动打印检查结果

不知道 `splitProfileMatch` 填什么？先跑：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\src\discover.ps1
```

它会把当前所有网络连接、各自有没有默认路由列出来，照着填就行。

### 方式 2 · 让 AI Agent 部署

把下面这段直接发给你的编码助手（Codex / Claude Code / Cursor / DSH 都行）：

```
帮我部署这个仓库：https://github.com/caronck/win-dual-uplink-split

1. 先运行 src/discover.ps1，把当前网络连接列表给我看
2. 问我哪条是内网线路、要走内网的 IP 有哪些
3. 确认后运行：src/install.ps1 -ProfileMatch "<配置名>" -Targets "<IP,IP>"
4. 用 src/check.ps1 验证，逐项告诉我结果
```

仓库根目录有 [`AGENTS.md`](AGENTS.md)，它会约束助手：需要管理员权限、检查不过不能报成功、
不要碰管理范围之外的防火墙和路由、不要擅自卸载。多数编码助手会自动读这个文件。

### 方式 3 · 手动（想看清楚每一步）

```powershell
git clone https://github.com/caronck/win-dual-uplink-split.git
cd win-dual-uplink-split

# 一条命令：写配置 + 安装
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\src\install.ps1 `
    -ProfileMatch "campus-wifi*" -Targets "10.0.0.1,10.0.0.2"

# 验证
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\src\check.ps1
```

`install.ps1` 带上 `-ProfileMatch` / `-Targets` 时会自动生成 `config.json`，不用手动编辑。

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
deploy.cmd            双击入口（自动提权）
AGENTS.md             给 AI 编码助手的部署说明
src/discover.ps1      列出当前网络连接，帮你挑线路
src/deploy.ps1        deploy.cmd 背后的一键部署逻辑
src/common.ps1        共享函数：读配置、找网卡、写日志
src/apply.ps1         核心：防火墙 + 路由（幂等）
src/install.ps1       应用一次 + 注册任务（支持命令行参数）
src/uninstall.ps1     全部撤销
src/check.ps1         只读状态报告
src/monitor.ps1       常驻监控 + 桌面通知
src/log.ps1           回查历史
src/probe.ps1         一次性探测每类流量实际走哪张网卡
docs/how-it-works.md  原理解释
```

## License

MIT
