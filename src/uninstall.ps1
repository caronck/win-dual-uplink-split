<#
  彻底卸载：删除任务、规则、主机路由，恢复分流网卡的 DHCP 默认路由。
  带电脑去别的网络之前先跑这个。需要管理员权限。
#>
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'common.ps1')

if (-not (Test-IsAdmin)) { throw '请在管理员 PowerShell 里运行。' }

$groupName = 'Dual uplink split'
$targets   = @()
try {
    $config    = Get-SplitConfig
    $groupName = $config.GroupName
    $targets   = $config.Targets
} catch {
    Write-Host '（没有读到 config.json，按默认值卸载）' -ForegroundColor Yellow
}

Write-Host '停止并删除任务 ...'
foreach ($name in $SplitTaskName, $MonitorTaskName) {
    if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) {
        Stop-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
        Write-Host "  已删除 $name"
    }
}

Write-Host '停止监控进程 ...'
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -match '-File\s+"?[^"]*monitor\.ps1' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

Write-Host '删除防火墙规则 ...'
$active = @(Get-NetFirewallRule -PolicyStore ActiveStore -Group $groupName -ErrorAction SilentlyContinue)
if ($active.Count -gt 0) { $active | Remove-NetFirewallRule -ErrorAction SilentlyContinue }
$persistent = @(Get-NetFirewallRule -PolicyStore PersistentStore -Group $groupName -ErrorAction SilentlyContinue)
if ($persistent.Count -gt 0) { $persistent | Remove-NetFirewallRule -ErrorAction SilentlyContinue }
Write-Host ("  已删除 {0} 条规则" -f ($active.Count + $persistent.Count))

Write-Host '删除主机路由 ...'
foreach ($target in $targets) {
    Get-NetRoute -DestinationPrefix "$target/32" -ErrorAction SilentlyContinue |
        Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue
}

Write-Host '恢复 Wi-Fi 网卡的 DHCP 默认路由 ...'
Get-NetAdapter -Physical | Where-Object { $_.InterfaceDescription -match 'Wi-Fi|Wireless' } | ForEach-Object {
    foreach ($family in 'IPv4', 'IPv6') {
        Set-NetIPInterface -InterfaceIndex $_.InterfaceIndex -AddressFamily $family -IgnoreDefaultRoutes Disabled -PolicyStore ActiveStore -ErrorAction SilentlyContinue
    }
    Write-Host ("  已恢复 {0}" -f $_.Name)
}

Write-Host ''
Write-Host '完成。断开再重连一次 Wi-Fi（或运行 ipconfig /renew）即可拿回默认路由。' -ForegroundColor Green
