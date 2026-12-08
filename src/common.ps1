<#
  共享函数：读配置、找网卡、写日志。所有脚本都 dot-source 本文件。
#>
$script:RepoRoot   = Split-Path -Parent $PSScriptRoot
$script:ConfigPath = Join-Path $script:RepoRoot 'config.json'
$script:LogDir     = Join-Path $script:RepoRoot 'logs'

$script:SplitTaskName   = 'DualUplinkSplit'
$script:MonitorTaskName = 'DualUplinkMonitor'

function Get-LogDir {
    if (-not (Test-Path -LiteralPath $script:LogDir)) {
        New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null
    }
    return $script:LogDir
}

function Get-SplitConfig {
    if (-not (Test-Path -LiteralPath $script:ConfigPath)) {
        throw "找不到配置文件：$($script:ConfigPath)`n请把 config.example.json 复制成 config.json 后修改。"
    }

    $raw = Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json

    $targets = @($raw.targets | Where-Object { $_ })
    if ($targets.Count -eq 0) {
        throw 'config.json 里的 targets 不能为空。'
    }
    foreach ($target in $targets) {
        if ($target -notmatch '^\d{1,3}(\.\d{1,3}){3}$') {
            throw "targets 目前只支持单个 IPv4 地址（不支持网段）：$target"
        }
    }

    [pscustomobject]@{
        SplitProfileMatch = if ($raw.splitProfileMatch) { [string]$raw.splitProfileMatch } else { '*' }
        Targets           = $targets
        GroupName         = if ($raw.groupName) { [string]$raw.groupName } else { 'Dual uplink split' }
        MonitorSeconds    = if ($raw.monitorSeconds) { [int]$raw.monitorSeconds } else { 10 }
        HeartbeatSeconds  = if ($raw.heartbeatSeconds) { [int]$raw.heartbeatSeconds } else { 60 }
        TcpPort           = if ($raw.tcpPort) { [int]$raw.tcpPort } else { 22 }
    }
}

function Get-SplitProfile {
    param([Parameter(Mandatory)] $Config)

    $found = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like $Config.SplitProfileMatch })

    if ($found.Count -eq 0) { return $null }
    return $found[0]
}

function Write-SplitLog {
    param(
        [Parameter(Mandatory)] [string]$Path,
        [Parameter(Mandatory)] [string]$Text,
        [int]$LimitBytes = 262144
    )

    try {
        if (Test-Path -LiteralPath $Path) {
            if ((Get-Item -LiteralPath $Path).Length -gt $LimitBytes) {
                Move-Item -LiteralPath $Path -Destination ($Path + '.1') -Force
            }
        }
        Add-Content -LiteralPath $Path -Value ((Get-Date).ToString('s') + ' ' + $Text) -Encoding UTF8
    } catch {
    }
}

function Test-IsAdmin {
    return ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltinRole]::Administrator)
}
