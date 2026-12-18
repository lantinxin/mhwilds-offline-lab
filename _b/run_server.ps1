$ErrorActionPreference = "Stop"
$here = Split-Path $PSScriptRoot -Parent
$port = if ($args.Count -ge 1) { $args[0] } else { "443" }

# 复用 _kit\kit\common.ps1 的 Python 定位（跳过 Microsoft Store 的 0 字节占位符）
$pyExe = "python"
$common = Join-Path $here "_kit\kit\common.ps1"
if (Test-Path $common) {
    . $common
    $resolved = Get-PythonExe
    if ($resolved) { $pyExe = $resolved }
    else {
        Write-Host "找不到可用的 Python 解释器：" -ForegroundColor Red
        Get-PythonNotFoundHelp | ForEach-Object { Write-Host ("  " + $_) -ForegroundColor Yellow }
        exit 1
    }
}

Write-Host "启动 MHWilds 离线服务桩 ..." -ForegroundColor Cyan
Write-Host ("  python : " + $pyExe)
Write-Host ("  script : " + (Join-Path $here "stub\stub_server.py"))
Write-Host ("  port   : " + $port)
Write-Host "  停止   : Ctrl-C"
Write-Host ""

& $pyExe (Join-Path $here "stub\stub_server.py") --port $port
