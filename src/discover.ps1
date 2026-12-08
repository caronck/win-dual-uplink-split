<#
  列出本机所有网络连接，方便挑选「哪条走内网、哪条走公网」。
  只读，普通权限即可。给 AI Agent 或人用都行。
#>
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'common.ps1')

$profiles = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue)
$defaultIndexes = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
    Select-Object -ExpandProperty InterfaceIndex)

$rows = foreach ($profile in $profiles) {
    $index = $profile.InterfaceIndex
    $adapter = Get-NetAdapter -InterfaceIndex $index -ErrorAction SilentlyContinue
    $ip = @(Get-NetIPAddress -InterfaceIndex $index -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -notlike '169.254.*' } | Select-Object -First 1)
    $defaults = @(Get-NetRoute -InterfaceIndex $index -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue)

    [pscustomobject]@{
        网络配置名 = $profile.Name
        网卡       = $profile.InterfaceAlias
        索引       = $index
        IPv4       = if ($ip) { $ip.IPAddress } else { '-' }
        '默认路由' = if ($defaults.Count -gt 0) { '有（' + $defaults[0].NextHop + '）' } else { '无' }
        描述       = if ($adapter) { $adapter.InterfaceDescription } else { '-' }
    }
}

Write-Host '=== 当前网络连接 ===' -ForegroundColor Cyan
$rows | Format-Table -AutoSize

Write-Host '=== 公网默认出口 ===' -ForegroundColor Cyan
Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
    Sort-Object RouteMetric |
    Format-Table DestinationPrefix, InterfaceAlias, NextHop, RouteMetric -AutoSize

Write-Host '=== 建议 ===' -ForegroundColor Cyan
Write-Host '1. 「有默认路由」的那条是日常上网线路（热点 / 随身 Wi-Fi）。'
Write-Host '2. 「无默认路由」的那条通常才是内网线路。'
Write-Host '3. 把内网线路的「网络配置名」填进 splitProfileMatch，把要直连的服务器 IP 填进 targets。'
Write-Host ''

# 猜一条最可能是“内网”的：优先没有默认路由的那条
$candidate = $profiles | Where-Object { $defaultIndexes -notcontains $_.InterfaceIndex } | Select-Object -First 1
$guessNote = '（按“没有默认路由”猜的，不对就换）'
if (-not $candidate) {
    $candidate = $profiles | Select-Object -First 1
    $guessNote = '（所有线路都有默认路由，请自己确认哪条是内网）'
}

Write-Host '一条命令部署（管理员 PowerShell）：' -ForegroundColor Green
Write-Host ('  .\src\install.ps1 -ProfileMatch "{0}" -Targets "{1}"' -f `
    $(if ($candidate) { $candidate.Name } else { '你的内网WiFi' }), '10.0.0.1,10.0.0.2') -ForegroundColor Green
Write-Host ('  ' + $guessNote) -ForegroundColor DarkGray
