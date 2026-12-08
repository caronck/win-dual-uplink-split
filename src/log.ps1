<#
  回查历史：监控还活着吗、之前出过什么问题。只读，普通权限即可。
#>
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'common.ps1')

$logDir        = Join-Path $script:RepoRoot 'logs'
$statusPath    = Join-Path $logDir 'status.log'
$alertsPath    = Join-Path $logDir 'alerts.log'
$heartbeatPath = Join-Path $logDir 'heartbeat.txt'

function Test-NormalLine([string]$Line) {
    return ($Line -match '正常：') -or ($Line -match '未连接') -or ($Line -match '监控启动') -or ($Line -match 'No route warning')
}

Write-Host '=== 监控是否活着 ===' -ForegroundColor Cyan
if (Test-Path -LiteralPath $heartbeatPath) {
    $raw = (Get-Content -LiteralPath $heartbeatPath -Raw -Encoding UTF8).Trim()
    $parts = $raw -split '\|', 2
    $stamp = [datetime]::MinValue
    if ([datetime]::TryParse($parts[0], [ref]$stamp)) {
        $age = [int]((Get-Date) - $stamp).TotalSeconds
        $alive = $age -lt 120
        $color = if ($alive) { 'Green' } else { 'Red' }
        Write-Host ("心跳时间：{0}" -f $stamp) -ForegroundColor $color
        Write-Host ("距今：{0} 秒  -> {1}" -f $age, $(if ($alive) { '正常运行' } else { '监控可能已停止' })) -ForegroundColor $color
        if ($parts.Count -gt 1) { Write-Host ("当时状态：{0}" -f $parts[1]) }
    } else {
        Write-Host '心跳文件内容无法解析' -ForegroundColor Yellow
    }
} else {
    Write-Host '没有心跳文件：监控还没运行过' -ForegroundColor Yellow
}

Write-Host ''
Write-Host '=== 历史告警（末 20 条）===' -ForegroundColor Cyan
if (Test-Path -LiteralPath $alertsPath) {
    $lines = @(Get-Content -LiteralPath $alertsPath -Encoding UTF8 | Where-Object { $_.Trim() })
    if ($lines.Count -eq 0) {
        Write-Host '还没有任何告警' -ForegroundColor Green
    } else {
        $lines | Select-Object -Last 20 | ForEach-Object { Write-Host $_ -ForegroundColor Red }
        Write-Host ("（共 {0} 条）" -f $lines.Count) -ForegroundColor DarkGray
    }
} else {
    Write-Host '还没有任何告警' -ForegroundColor Green
}

Write-Host ''
Write-Host '=== 最近状态变化（末 15 条）===' -ForegroundColor Cyan
if (Test-Path -LiteralPath $statusPath) {
    Get-Content -LiteralPath $statusPath -Encoding UTF8 | Where-Object { $_.Trim() } | Select-Object -Last 15 |
        ForEach-Object {
            if (Test-NormalLine $_) { Write-Host $_ -ForegroundColor Gray }
            else { Write-Host $_ -ForegroundColor Red }
        }
} else {
    Write-Host '还没有状态记录' -ForegroundColor Yellow
}
