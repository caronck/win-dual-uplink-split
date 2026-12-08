<#
  监控。只读，只报警不改设置。普通用户即可运行。
  写三个文件到 logs\：
    status.log    状态变化
    alerts.log    只记异常
    heartbeat.txt 心跳（秒级时间戳），用来证明监控本身还活着
#>
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'common.ps1')

$config = Get-SplitConfig
$logDir = Get-LogDir
$statusPath    = Join-Path $logDir 'status.log'
$alertsPath    = Join-Path $logDir 'alerts.log'
$heartbeatPath = Join-Path $logDir 'heartbeat.txt'

$icon = New-Object Windows.Forms.NotifyIcon
$icon.Icon = [Drawing.SystemIcons]::Information
$icon.Text = 'Dual uplink split monitor'
$icon.Visible = $true

$last = ''
$tick = 0
Write-SplitLog -Path $statusPath -Text ("监控启动（PID " + $PID + "）")

function Test-Port {
    param([string]$Target, [int]$Port, [int]$TimeoutMs)
    $client = New-Object Net.Sockets.TcpClient
    try {
        $task = $client.ConnectAsync($Target, $Port)
        return ($task.Wait($TimeoutMs) -and $client.Connected)
    } catch {
        return $false
    } finally {
        $client.Dispose()
    }
}

$checkTcpEveryN = [Math]::Max(1, [int]($config.HeartbeatSeconds / $config.MonitorSeconds))
$heartbeatEveryN = [Math]::Max(1, [int]($config.HeartbeatSeconds / $config.MonitorSeconds))

try {
    while ($true) {
        $tick++
        $alerts = @()
        $state = ''

        try {
            $profile = Get-SplitProfile -Config $config
            if (-not $profile) {
                $state = "未连接匹配 '$($config.SplitProfileMatch)' 的网络（分流未生效，不存在泄漏风险）"
            } else {
                $index = $profile.InterfaceIndex

                $defaults = @(Get-NetRoute -InterfaceIndex $index -DestinationPrefix '0.0.0.0/0', '::/0' -ErrorAction SilentlyContinue)
                if ($defaults.Count -gt 0) { $alerts += "分流网卡上出现了 $($defaults.Count) 条默认路由" }

                foreach ($target in $config.Targets) {
                    $route = @(Find-NetRoute -RemoteIPAddress $target -ErrorAction SilentlyContinue | Where-Object { $_.NextHop })
                    if ($route.Count -eq 0 -or $route[0].InterfaceIndex -ne $index) {
                        $alerts += "$target 没有走分流网卡"
                    }
                }

                $rules = @(Get-NetFirewallRule -PolicyStore ActiveStore -Group $config.GroupName -ErrorAction SilentlyContinue)
                if ($rules.Count -lt 4) { $alerts += "防火墙规则缺失（$($rules.Count)/4）" }

                foreach ($ip in '1.1.1.1', '2606:4700:4700::1111') {
                    $route = @(Find-NetRoute -RemoteIPAddress $ip -ErrorAction SilentlyContinue | Where-Object { $_.NextHop })
                    if ($route.Count -gt 0 -and $route[0].InterfaceIndex -eq $index) {
                        $alerts += "公网 $ip 走了分流网卡"
                    }
                }

                if ($tick % $checkTcpEveryN -eq 0) {
                    foreach ($target in $config.Targets) {
                        if (-not (Test-Port -Target $target -Port $config.TcpPort -TimeoutMs 1500)) {
                            $alerts += "$target 的 $($config.TcpPort) 端口连不上"
                        }
                    }
                }

                if ($alerts.Count -eq 0) { $state = '正常：目标走分流网卡，公网不走，规则齐全' }
            }
        } catch {
            $state = "监控出错：$($_.Exception.Message)"
        }

        if (-not $state) { $state = $alerts -join ' | ' }

        $isOkay = ($state -like '正常*') -or ($state -like '未连接*')

        if ($state -ne $last) {
            Write-SplitLog -Path $statusPath -Text $state
            if (-not $isOkay) { Write-SplitLog -Path $alertsPath -Text $state }

            $kind = if ($isOkay) { 'Info' } else { 'Warning' }
            $tip = if ($state.Length -gt 250) { $state.Substring(0, 250) } else { $state }
            $icon.ShowBalloonTip(8000, 'Dual uplink split monitor', $tip, [Windows.Forms.ToolTipIcon]$kind)
            $last = $state
        }

        if ($tick % $heartbeatEveryN -eq 1) {
            try {
                Set-Content -LiteralPath $heartbeatPath -Value ((Get-Date).ToString('s') + '|' + $state) -Encoding UTF8
            } catch {
            }
        }

        Start-Sleep $config.MonitorSeconds
    }
} finally {
    $icon.Dispose()
}
