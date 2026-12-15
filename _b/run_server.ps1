$ErrorActionPreference = "Stop"
$here = Split-Path $PSScriptRoot -Parent
$port = if ($args.Count -ge 1) { $args[0] } else { "443" }

Write-Host "启动 MHWilds 离线服务桩 ..." -ForegroundColor Cyan
Write-Host ("  script : " + (Join-Path $here "stub\stub_server.py"))
Write-Host ("  port   : " + $port)
Write-Host "  停止   : Ctrl-C"
Write-Host ""

python (Join-Path $here "stub\stub_server.py") --port $port
