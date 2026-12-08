<#
  安装：应用分流 + 注册计划任务。
  可以不带参数（读 config.json），也可以一条命令直接部署：

    .\src\install.ps1 -ProfileMatch "campus-wifi*" -Targets "10.0.0.1,10.0.0.2"

  给了参数会自动写入 config.json。需要管理员权限。
#>
[CmdletBinding()]
param(
    [string]$ProfileMatch,
    [string]$Targets,
    [string]$GroupName,
    [int]$TcpPort
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

# --- 参数优先：先落盘成 config.json -----------------------------------------
if ($ProfileMatch -or $Targets -or $GroupName -or $TcpPort) {
    $existing = $null
    if (Test-Path -LiteralPath $script:ConfigPath) {
        try { $existing = Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
    }

    $targetList = @()
    if ($Targets) {
        $targetList = @($Targets -split '[,;\s]+' | Where-Object { $_ })
    } elseif ($existing -and $existing.targets) {
        $targetList = @($existing.targets)
    }
    if ($targetList.Count -eq 0) {
        throw '没有目标地址。请加 -Targets "10.0.0.1,10.0.0.2"，或先填好 config.json。'
    }

    $configObject = [ordered]@{
        splitProfileMatch = if ($ProfileMatch) { $ProfileMatch } elseif ($existing.splitProfileMatch) { $existing.splitProfileMatch } else { 'campus-wifi*' }
        targets           = $targetList
        groupName         = if ($GroupName) { $GroupName } elseif ($existing.groupName) { $existing.groupName } else { 'Dual uplink split' }
        monitorSeconds    = if ($existing.monitorSeconds) { [int]$existing.monitorSeconds } else { 10 }
        heartbeatSeconds  = if ($existing.heartbeatSeconds) { [int]$existing.heartbeatSeconds } else { 60 }
        tcpPort           = if ($TcpPort) { $TcpPort } elseif ($existing.tcpPort) { [int]$existing.tcpPort } else { 22 }
    }

    $configObject | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $script:ConfigPath -Encoding UTF8
    Write-Host ("配置已写入：{0}" -f $script:ConfigPath)
}

if (-not (Test-IsAdmin)) { throw '请在管理员 PowerShell 里运行。' }

$config        = Get-SplitConfig
$applyScript   = Join-Path $PSScriptRoot 'apply.ps1'
$monitorScript = Join-Path $PSScriptRoot 'monitor.ps1'

Write-Host '1/3  正在应用分流 ...'
& $applyScript

Write-Host '2/3  注册守护任务 ...'
$applyAction = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $applyScript)
$applyPrincipal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$applySettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 5)

$startup = New-ScheduledTaskTrigger -AtStartup
$repeat = New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(2)) `
    -RepetitionInterval (New-TimeSpan -Minutes 5) -RepetitionDuration (New-TimeSpan -Days 3650)
$startup.Repetition = $repeat.Repetition
$triggers = @($startup)

try {
    $class = Get-CimClass -ClassName MSFT_TaskEventTrigger -Namespace Root/Microsoft/Windows/TaskScheduler
    $eventTrigger = New-CimInstance -CimClass $class -ClientOnly
    $eventTrigger.Enabled = $true
    $eventTrigger.Subscription = '<QueryList><Query Id="0" Path="Microsoft-Windows-NetworkProfile/Operational"><Select Path="Microsoft-Windows-NetworkProfile/Operational">*[System[(EventID=10000)]]</Select></Query></QueryList>'
    $triggers += $eventTrigger
    Write-Host '     已添加“网络连接”触发器'
} catch {
    Write-Host ('     跳过“网络连接”触发器：{0}' -f $_.Exception.Message) -ForegroundColor Yellow
}

Register-ScheduledTask -TaskName $SplitTaskName -Action $applyAction -Trigger $triggers `
    -Principal $applyPrincipal -Settings $applySettings -Force | Out-Null
Write-Host ("     {0} 已注册（SYSTEM：开机 + 网络连接 + 每 5 分钟）" -f $SplitTaskName)

Write-Host '3/3  注册监控 ...'
$oldMonitor = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -match '-File\s+"?[^"]*monitor\.ps1' })
foreach ($process in $oldMonitor) { Stop-Process -Id $process.ProcessId -Force -ErrorAction SilentlyContinue }

$me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$monitorAction = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $monitorScript)
$monitorPrincipal = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive
$monitorSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero)
$monitorTrigger = New-ScheduledTaskTrigger -AtLogOn -User $me

Register-ScheduledTask -TaskName $MonitorTaskName -Action $monitorAction -Trigger $monitorTrigger `
    -Principal $monitorPrincipal -Settings $monitorSettings -Force | Out-Null
Write-Host ("     {0} 已注册（登录时启动）" -f $MonitorTaskName)
Start-ScheduledTask -TaskName $MonitorTaskName
Start-Sleep -Seconds 2

Write-Host ''
Write-Host '=== 检查结果 ===' -ForegroundColor Cyan
& (Join-Path $PSScriptRoot 'check.ps1')
