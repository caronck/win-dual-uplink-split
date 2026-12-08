<#
  安装：立即应用一次分流，并注册两个计划任务。
  需要管理员权限。运行一次即可。
#>
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

if (-not (Test-IsAdmin)) { throw '请在管理员 PowerShell 里运行。' }

$applyScript   = Join-Path $PSScriptRoot 'apply.ps1'
$monitorScript = Join-Path $PSScriptRoot 'monitor.ps1'
$config        = Get-SplitConfig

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
