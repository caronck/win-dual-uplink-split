<#
  应用分流，做三件事：
    1. 持久防火墙规则：分流网卡只允许访问目标地址、DHCP 服务器和广播。
    2. 给分流网卡启用 IgnoreDefaultRoutes，并移除它已有的默认路由。
    3. 给每个目标地址加一条 /32 路由，走分流网卡的网关。

  幂等：可以反复运行。需要管理员权限。用 -DryRun 只看计划。
#>
[CmdletBinding()]
param([switch]$DryRun)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

$config  = Get-SplitConfig
$logPath = Join-Path (Get-LogDir) 'apply.log'

function Write-Log {
    param([string]$Message)
    if ($DryRun) { Write-Host $Message }
    else { Write-SplitLog -Path $logPath -Text $Message }
}

function ConvertTo-Number {
    param([string]$Address)
    $bytes = [Net.IPAddress]::Parse($Address).GetAddressBytes()
    [Array]::Reverse($bytes)
    return [uint32][BitConverter]::ToUInt32($bytes, 0)
}

function ConvertFrom-Number {
    param([uint32]$Number)
    $bytes = [BitConverter]::GetBytes($Number)
    [Array]::Reverse($bytes)
    return ([Net.IPAddress]::new($bytes)).ToString()
}

# 把 0.0.0.1 - 255.255.255.254 中排除 $Excluded 之后的部分表示成 CIDR 列表。
function Get-ComplementRanges {
    param([string[]]$Excluded)

    $holes  = @($Excluded | ForEach-Object { ConvertTo-Number $_ } | Sort-Object -Unique)
    $result = New-Object System.Collections.Generic.List[string]
    [uint64]$start = 1

    foreach ($hole in $holes) {
        [uint64]$h = $hole
        while ($start -lt $h) {
            [uint64]$size = 1
            while ((($start % ($size * 2)) -eq 0) -and (($start + $size * 2) -le $h)) {
                $size = $size * 2
            }
            $address = ConvertFrom-Number ([uint32]$start)
            if ($size -eq 1) {
                $result.Add($address)
            } else {
                $prefix = 32 - [int][Math]::Log($size, 2)
                $result.Add(('{0}/{1}' -f $address, $prefix))
            }
            $start = $start + $size
        }
        $start = $h + 1
    }
    return $result.ToArray()
}

if (-not (Test-IsAdmin) -and -not $DryRun) {
    Write-Log '错误：需要管理员权限'
    throw '需要管理员权限运行。'
}

# --- 找分流网卡 ------------------------------------------------------------
$profile = Get-SplitProfile -Config $config
if (-not $profile) {
    Write-Log "跳过：没有连上匹配 '$($config.SplitProfileMatch)' 的网络"
    return
}
$ifIndex = $profile.InterfaceIndex
$ifAlias = $profile.InterfaceAlias

$addresses = @(Get-NetIPAddress -InterfaceIndex $ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object { $_.IPAddress -notlike '169.254.*' })
if ($addresses.Count -eq 0) {
    Write-Log "跳过：$ifAlias 上没有 IPv4 地址"
    return
}
$localIp = $addresses[0].IPAddress
$prefix  = $addresses[0].PrefixLength

# --- 网关和 DHCP（默认路由被忽略后，只能从注册表读）-------------------------
$nic = Get-NetAdapter -InterfaceIndex $ifIndex -ErrorAction SilentlyContinue
$reg = $null
if ($nic -and $nic.InterfaceGuid) {
    $key = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\' + $nic.InterfaceGuid
    $reg = Get-ItemProperty -Path $key -ErrorAction SilentlyContinue
}

$gateway = $null
if ($reg) {
    if ($reg.DhcpDefaultGateway) { $gateway = @($reg.DhcpDefaultGateway)[0] }
    elseif ($reg.DefaultGateway) { $gateway = @($reg.DefaultGateway)[0] }
}
if (-not $gateway) {
    $adapterConfig = Get-CimInstance Win32_NetworkAdapterConfiguration -Filter "InterfaceIndex=$ifIndex" -ErrorAction SilentlyContinue
    if ($adapterConfig -and $adapterConfig.DefaultIPGateway) { $gateway = @($adapterConfig.DefaultIPGateway)[0] }
}
if (-not $gateway) {
    $existing = Get-NetRoute -DestinationPrefix ($config.Targets[0] + '/32') -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($existing) { $gateway = $existing.NextHop }
}
if (-not $gateway) {
    Write-Log "跳过：无法确定 $ifAlias 的网关"
    return
}

$dhcpServer = $null
if ($adapterConfig -and $adapterConfig.DHCPServer) { $dhcpServer = $adapterConfig.DHCPServer }
if (-not $dhcpServer -and $reg -and $reg.DhcpServer) { $dhcpServer = @($reg.DhcpServer)[0] }
if (-not $dhcpServer) { $dhcpServer = $gateway }

# --- 1. 防火墙规则（持久） --------------------------------------------------
$persistent = @(Get-NetFirewallRule -PolicyStore PersistentStore -Group $config.GroupName -ErrorAction SilentlyContinue)
if ($persistent.Count -ne 4) {
    if ($persistent.Count -gt 0) {
        Write-Log "重建防火墙规则（现有 $($persistent.Count) 条，应为 4 条）"
        if (-not $DryRun) { $persistent | Remove-NetFirewallRule }
    }

    $holes  = @($config.Targets) + @($dhcpServer, '255.255.255.255')
    $ranges = Get-ComplementRanges -Excluded $holes
    Write-Log "在 $ifAlias 上创建 4 条持久拦截规则；放行：$($holes -join ', ')"

    if (-not $DryRun) {
        $common = @{
            InterfaceAlias = $ifAlias
            Direction      = 'Outbound'
            Action         = 'Block'
            PolicyStore    = 'PersistentStore'
            Group          = $config.GroupName
        }
        New-NetFirewallRule @common -DisplayName 'Split: block other IPv4' -RemoteAddress $ranges | Out-Null
        New-NetFirewallRule @common -DisplayName 'Split: block IPv6' -RemoteAddress '::/1', '8000::/1' | Out-Null
        New-NetFirewallRule @common -DisplayName 'Split: restrict DHCP destinations TCP' -RemoteAddress $dhcpServer, '255.255.255.255' -Protocol TCP | Out-Null
        New-NetFirewallRule @common -DisplayName 'Split: restrict DHCP destinations UDP' -RemoteAddress $dhcpServer, '255.255.255.255' -Protocol UDP -RemotePort '1-66', '68-65535' | Out-Null
    }
}

# --- 2. 分流网卡不允许有默认路由 --------------------------------------------
foreach ($family in 'IPv4', 'IPv6') {
    $iface = Get-NetIPInterface -InterfaceIndex $ifIndex -AddressFamily $family -ErrorAction SilentlyContinue
    if ($iface -and $iface.IgnoreDefaultRoutes -ne 'Enabled') {
        Write-Log "启用 $ifAlias 的 $family 默认路由忽略"
        if (-not $DryRun) {
            Set-NetIPInterface -InterfaceIndex $ifIndex -AddressFamily $family -IgnoreDefaultRoutes Enabled -PolicyStore ActiveStore
        }
    }
}

$defaults = @(Get-NetRoute -InterfaceIndex $ifIndex -DestinationPrefix '0.0.0.0/0', '::/0' -ErrorAction SilentlyContinue)
if ($defaults.Count -gt 0) {
    Write-Log "移除 $ifAlias 上的 $($defaults.Count) 条默认路由"
    if (-not $DryRun) { $defaults | Remove-NetRoute -Confirm:$false }
}

# --- 3. 目标地址的主机路由 --------------------------------------------------
foreach ($target in $config.Targets) {
    $destination = "$target/32"
    $current = @(Get-NetRoute -DestinationPrefix $destination -ErrorAction SilentlyContinue |
        Where-Object { $_.InterfaceIndex -eq $ifIndex })

    if ($current.Count -eq 0) {
        Write-Log "添加路由 $destination 经 $gateway（$ifAlias）"
        if (-not $DryRun) {
            New-NetRoute -DestinationPrefix $destination -InterfaceIndex $ifIndex -NextHop $gateway -PolicyStore ActiveStore | Out-Null
        }
    } elseif ($current[0].NextHop -ne $gateway) {
        Write-Log "修正路由 $destination（$($current[0].NextHop) -> $gateway）"
        if (-not $DryRun) {
            Remove-NetRoute -DestinationPrefix $destination -InterfaceIndex $ifIndex -Confirm:$false -ErrorAction SilentlyContinue
            New-NetRoute -DestinationPrefix $destination -InterfaceIndex $ifIndex -NextHop $gateway -PolicyStore ActiveStore | Out-Null
        }
    }
}

Write-Log "完成：网卡=$ifAlias 本机=$localIp/$prefix 网关=$gateway DHCP=$dhcpServer 目标数=$($config.Targets.Count)"
if ($DryRun) { Write-Host '干跑完成（未做任何修改）' }
