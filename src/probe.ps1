<#
  一次性探测：每类流量实际从哪张网卡出去。只读。
  用法：probe.ps1 -Label "TUN on / proxy on"
#>
param([string]$Label = '当前状态')

[Console]::OutputEncoding = [Text.Encoding]::UTF8
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'common.ps1')

$config = Get-SplitConfig

function Get-SourceAddress {
    param([string]$Target, [int]$Port, [int]$TimeoutMs = 3000)
    $client = New-Object Net.Sockets.TcpClient
    try {
        $task = $client.ConnectAsync($Target, $Port)
        if ($task.Wait($TimeoutMs) -and $client.Connected) {
            return [pscustomobject]@{ Ok = $true; Local = $client.Client.LocalEndPoint.Address.ToString(); Error = '' }
        }
        return [pscustomobject]@{ Ok = $false; Local = ''; Error = '超时' }
    } catch {
        $inner = $_.Exception.InnerException
        $message = if ($inner) { $inner.Message } else { $_.Exception.Message }
        return [pscustomobject]@{ Ok = $false; Local = ''; Error = $message }
    } finally {
        $client.Dispose()
    }
}

$proxy = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
$sysProxy = if ($proxy.ProxyEnable -eq 1) { $proxy.ProxyServer } else { '关闭' }
$profile = Get-SplitProfile -Config $config
$splitIndex = if ($profile) { $profile.InterfaceIndex } else { $null }
$splitIp = if ($splitIndex) {
    (Get-NetIPAddress -InterfaceIndex $splitIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1).IPAddress
} else { '' }
$splitDefaults = if ($splitIndex) {
    @(Get-NetRoute -InterfaceIndex $splitIndex -DestinationPrefix '0.0.0.0/0', '::/0' -ErrorAction SilentlyContinue).Count
} else { 0 }

Write-Host ''
Write-Host ('========== ' + $Label + ' ==========') -ForegroundColor Cyan
Write-Host ("系统代理        ：{0}" -f $sysProxy)
Write-Host ("分流网络        ：{0}（{1}）  默认路由：{2} 条" -f $(if ($splitIndex) { '已连接' } else { '未连接' }), $splitIp, $splitDefaults)

$public = Get-SourceAddress -Target '1.1.1.1' -Port 443
Write-Host ("直连 1.1.1.1:443      -> 通={0} 源地址={1} {2}" -f $public.Ok, $public.Local, $public.Error)

$proxyProcess = Get-Process -Name 'verge-mihomo', 'clash-meta', 'mihomo' -ErrorAction SilentlyContinue | Select-Object -First 1
if ($proxyProcess) {
    $connections = @(Get-NetTCPConnection -State Established -OwningProcess $proxyProcess.Id -ErrorAction SilentlyContinue |
        Where-Object { $_.RemoteAddress -notlike '198.18.*' -and $_.RemoteAddress -notlike '127.*' -and $_.RemoteAddress -notlike '::1' })
    $sources = @($connections | Group-Object LocalAddress | ForEach-Object { '{0}（{1} 条）' -f $_.Name, $_.Count })
    Write-Host ("代理出网连接    ：{0}" -f ($(if ($sources.Count) { $sources -join ' ' } else { '当前没有已建立连接' })))
}

Write-Host '目标：'
foreach ($target in $config.Targets) {
    $probe = Get-SourceAddress -Target $target -Port $config.TcpPort
    $viaSplit = ($splitIndex -ne $null -and $probe.Local -and $probe.Local -ne '')
    Write-Host ("  {0,-15} 端口={1,-6} 源地址={2,-15}" -f $target, $config.TcpPort, $probe.Local)
}

if ($splitIp) {
    $blocked = '未知'
    $socket = New-Object Net.Sockets.Socket([Net.Sockets.AddressFamily]::InterNetwork, [Net.Sockets.SocketType]::Stream, [Net.Sockets.ProtocolType]::Tcp)
    try {
        $socket.Bind((New-Object Net.IPEndPoint([Net.IPAddress]::Parse($splitIp), 0)))
        $socket.Connect('8.8.8.8', 53)
        $blocked = '未被拦截（居然连上了！）'
    } catch {
        $inner = $_.Exception.InnerException
        $message = if ($inner) { $inner.Message } else { $_.Exception.Message }
        $blocked = '已拦截：' + $message
    } finally {
        $socket.Dispose()
    }
    Write-Host ("用分流网卡访问其它公网地址：{0}" -f $blocked)
}

$leaks = @(Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue |
    Where-Object { $_.LocalAddress -eq $splitIp -and $config.Targets -notcontains $_.RemoteAddress })
Write-Host ("分流网卡上发往非目标的连接：{0} 条" -f $leaks.Count)
$leaks | Select-Object -First 8 | ForEach-Object { "   {0} -> {1}:{2}" -f $_.LocalAddress, $_.RemoteAddress, $_.RemotePort }
