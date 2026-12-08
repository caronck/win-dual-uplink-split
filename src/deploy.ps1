<#
  一键部署入口：双击 deploy.cmd 即可。
    - 没有 config.json：生成一份并打开记事本让你填
    - 已经有 config.json：请求管理员权限，然后安装
#>
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

if (-not (Test-Path -LiteralPath $script:ConfigPath)) {
    Copy-Item -LiteralPath (Join-Path $script:RepoRoot 'config.example.json') -Destination $script:ConfigPath
    Write-Host ''
    Write-Host '已生成 config.json，请改两处：' -ForegroundColor Yellow
    Write-Host '  1. splitProfileMatch —— 内网 Wi-Fi 的“网络配置名”（可以带 * 通配）'
    Write-Host '  2. targets           —— 要走内网那张网卡的服务器 IP'
    Write-Host ''
    Write-Host '不确定填什么？先运行：powershell -NoProfile -ExecutionPolicy Bypass -File .\src\discover.ps1'
    Write-Host '保存后重新双击 deploy.cmd。'
    Start-Process notepad.exe $script:ConfigPath
    return
}

if (-not (Test-IsAdmin)) {
    Write-Host '需要管理员权限，正在请求提权（会弹一次 UAC）...'
    Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-NoExit', '-File', ('"{0}"' -f $PSCommandPath)
    ) | Out-Null
    return
}

& (Join-Path $PSScriptRoot 'install.ps1')
