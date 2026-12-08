<#
  只读状态报告：分流网卡有没有默认路由、公网走哪、目标走哪、规则在不在、端口通不通。
  普通权限即可运行。
#>
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'common.ps1')

$config  = Get-SplitConfig
$isAdmin = Test-IsAdmin

function Mark([bool]$Good) { if ($Good) { '正常' } else { '异常' } }

Write-Host '=== 网卡 ===' -ForegroundColor Cyan
Get-NetAdapter | Where-Object Status -eq 'Up' | Sort-Object InterfaceIndex |
    Format-Table Name, InterfaceIndex, InterfaceDescription, Status -AutoSize

$profile = Get-SplitProfile -Config $config
$splitIndex = $null
Write-Host '=== 分流网卡 ===' -ForegroundColor Cyan
if (-not $profile) {
    Write-Host ("没有连上匹配 '{0}' 的网络" -f $config.SplitProfileMatch) -ForegroundColor Yellow
} else {
    $splitIndex = $profile.InterfaceIndex
    Write-Host ("配置名={0}  网卡={1}  索引={2}" -f $profile.Name, $profile.InterfaceAlias, $splitIndex)
}

Write-Host '=== 默认路由 ===' -ForegroundColor Cyan
$defaults = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0', '::/0' -ErrorAction SilentlyContinue |
    Sort-Object DestinationPrefix, RouteMetric)
$defaults | Format-Table DestinationPrefix, InterfaceAlias, NextHop, RouteMetric -AutoSize

$leak = @($defaults | Where-Object { $splitIndex -ne $null -and $_.InterfaceIndex -eq $splitIndex })
$leakColor = if ($leak.Count -eq 0) { 'Green' } else { 'Red' }
Write-Host ("分流网卡上的默认路由：{0} 条  -> {1}" -f $leak.Count, (Mark ($leak.Count -eq 0))) -ForegroundColor $leakColor

Write-Host '=== 公网出口 ===' -ForegroundColor Cyan
foreach ($ip in '1.1.1.1', '2606:4700:4700::1111') {
    $route = @(Find-NetRoute -RemoteIPAddress $ip -ErrorAction SilentlyContinue | Where-Object { $_.NextHop })
    if ($route.Count -eq 0) {
        Write-Host ("{0} -> 无路由" -f $ip) -ForegroundColor Yellow
    } else {
        $viaSplit = ($splitIndex -ne $null -and $route[0].InterfaceIndex -eq $splitIndex)
        $color = if ($viaSplit) { 'Red' } else { 'Green' }
        Write-Host ("{0} -> {1}（下一跳 {2}）  {3}" -f $ip, $route[0].InterfaceAlias, $route[0].NextHop, (Mark (-not $viaSplit))) -ForegroundColor $color
    }
}

Write-Host '=== 目标路由 ===' -ForegroundColor Cyan
foreach ($target in $config.Targets) {
    $route = @(Find-NetRoute -RemoteIPAddress $target -ErrorAction SilentlyContinue | Where-Object { $_.NextHop })
    $viaSplit = ($splitIndex -ne $null -and $route.Count -gt 0 -and $route[0].InterfaceIndex -eq $splitIndex)
    $color = if ($viaSplit) { 'Green' } else { 'Red' }
    $alias = if ($route.Count -gt 0) { $route[0].InterfaceAlias } else { '无' }
    $hop = if ($route.Count -gt 0) { $route[0].NextHop } else { '-' }
    Write-Host ("{0} -> {1}（{2}）  {3}" -f $target, $alias, $hop, (Mark $viaSplit)) -ForegroundColor $color
}

Write-Host '=== 防火墙 ===' -ForegroundColor Cyan
$rules   = @(Get-NetFirewallRule -PolicyStore ActiveStore -Group $config.GroupName -ErrorAction SilentlyContinue)
$persist = @(Get-NetFirewallRule -PolicyStore PersistentStore -Group $config.GroupName -ErrorAction SilentlyContinue)
$ruleColor = if ($rules.Count -ge 4) { 'Green' } else { 'Red' }
Write-Host ("生效规则：{0} 条   持久规则：{1} 条   -> {2}" -f $rules.Count, $persist.Count, (Mark ($rules.Count -ge 4 -and $persist.Count -eq 4))) -ForegroundColor $ruleColor
$rules | Format-Table DisplayName, Enabled, Direction, Action -AutoSize

Write-Host '=== 目标端口连通性 ===' -ForegroundColor Cyan
foreach ($target in $config.Targets) {
    $client = New-Object Net.Sockets.TcpClient
    $ok = $false
    try {
        $task = $client.ConnectAsync($target, $config.TcpPort)
        $ok = $task.Wait(2000) -and $client.Connected
    } catch {
    } finally {
        $client.Dispose()
    }
    $okColor = if ($ok) { 'Green' } else { 'Red' }
    Write-Host ("{0}:{1}  {2}" -f $target, $config.TcpPort, (Mark $ok)) -ForegroundColor $okColor
}

Write-Host '=== 自动化 ===' -ForegroundColor Cyan
foreach ($name in $script:SplitTaskName, $script:MonitorTaskName) {
    $task = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    if ($task) {
        $info = Get-ScheduledTaskInfo -TaskName $name -ErrorAction SilentlyContinue
        Write-Host ("{0}：{1}  上次运行={2}  结果=0x{3:X}" -f $name, $task.State, $info.LastRunTime, $info.LastTaskResult)
    } elseif ($isAdmin) {
        Write-Host ("{0}：未注册" -f $name) -ForegroundColor Yellow
    } else {
        Write-Host ("{0}：无法确认（SYSTEM 任务，普通权限看不到；用管理员窗口运行本脚本可确认）" -f $name) -ForegroundColor Yellow
    }
}

$monitor = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -match '-File\s+"?[^"]*monitor\.ps1' }
Write-Host ("监控进程：{0}" -f ($(if ($monitor) { '运行中（PID ' + $monitor[0].ProcessId + '）' } else { '未运行' })))
