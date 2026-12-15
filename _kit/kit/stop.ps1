. (Join-Path $PSScriptRoot "common.ps1")
$P = Get-KitPaths

Write-Head "停止服务桩"
$sp = Get-StubPid
if ($sp) {
    Stop-Process -Id $sp -Force -ErrorAction SilentlyContinue
    Write-Ok ("已停止 PID " + $sp)
} else {
    Write-Info "桩本来就没在运行"
}

if (Test-GameRunning) {
    Write-Warn2 "游戏仍在运行。桩已关闭后游戏会报通讯错误，建议一并退出。"
}
