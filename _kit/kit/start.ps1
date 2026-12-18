param(
    [string]$GameDir,
    [switch]$Online
)

. (Join-Path $PSScriptRoot "common.ps1")
$P = Get-KitPaths

Write-Head "启动离站环境"

# ---- 前置检查 ----
if (-not (Test-CaInstalled)) {
    Write-Warn2 "根证书未安装，客户端会报证书错误。建议先跑 [1] 一键安装。"
}
if (-not (Test-HostsConfigured)) {
    Write-Warn2 "hosts 未配置，游戏会连真实服务器（而不是本地桩）。建议先跑 [1]。"
}

# ---- 证书自检 / 自动签发 ----
# make_certs.py 是增量的：已有证书有效就复用，缺失、过期、或"还没生效"
# （系统时间被改过时会出现）都会自动重签；同时会补上 _default 兜底证书。
$mk = Join-Path $P.Certs "make_certs.py"
if (Test-Path $mk) {
    Write-Info "证书自检（缺失/过期/时间无效会自动重签）..."
    # 走 Invoke-Native：5.1 下原生程序的 stderr 会抛 NativeCommandError（见 common.ps1）
    $mkRes = Invoke-Python -Arguments @($mk)
    $mkRes.Output | Select-Object -Last 3 | ForEach-Object {
        Write-Host ("    " + $_) -ForegroundColor DarkGray
    }
    $defCrt = Join-Path $P.Certs "leaf\_default.crt"
    if (-not (Test-Path $defCrt)) {
        Write-Warn2 "缺少 _default 证书（无 SNI 连接可能被客户端拒绝）"
    }
}

$game = Get-GameDir -Override $GameDir -Interactive
if (-not $game) {
    Write-Err2 "找不到游戏目录。请用 -GameDir 指定，或确认 Steam 库路径。"
}

# ---- 停掉旧桩 ----
$old = Get-StubPid
if ($old) {
    Write-Info ("停掉已有桩 PID " + $old)
    Stop-Process -Id $old -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
}

# ---- 起桩 ----
$stubPy = Join-Path $P.Stub "stub_server.py"
$logs   = $P.Logs
New-Item -ItemType Directory -Force -Path $logs | Out-Null
$out = Join-Path $logs "server.out"
$err = Join-Path $logs "server.err"

$args = @(('"' + $stubPy + '"'), "--host", $STUB_HOST, "--port", $STUB_PORT)
if ($Online) { $args += "--upstream-live"; Write-Warn2 "在线模式：请求会转发到真实服务器并录制" }
else { Write-Info "离线模式：纯本地回放 routes.json" }
Write-Info ("监听地址：" + (Get-StubAddress))

$pyExe = Get-PythonExe
if (-not $pyExe) {
    Write-Err2 "找不到可用的 python"
    Get-PythonNotFoundHelp | ForEach-Object { Write-Host ("    " + $_) -ForegroundColor Yellow }
    return
}

$proc = Start-Process -FilePath $pyExe -ArgumentList $args -WindowStyle Hidden `
        -RedirectStandardOutput $out -RedirectStandardError $err -PassThru
Start-Sleep -Seconds 3

if (Test-StubRunning) {
    Write-Ok ("桩已启动 PID " + $proc.Id + "  监听 " + (Get-StubAddress))
} else {
    Write-Err2 "桩启动失败，看日志："
    $owner = Get-StubPortOwner
    if ($owner) { Write-Err2 ("" + (Get-StubAddress) + " 被 " + $owner + " 占用") }
    if (Test-Path $err) { Get-Content $err -Tail 10 | ForEach-Object { Write-Host ("    " + $_) -ForegroundColor Red } }
    return
}

# ---- 自检 ----
Write-Info "自检："
$selftest = Join-Path $P.Core "selftest.py"
if (Test-Path $selftest) {
    # 桩监听 0.0.0.0 时不能直接拿它当连接目标（Windows 上会挂住），改用 127.0.0.1 连
    $probeHost = $STUB_HOST
    if ($probeHost -eq "0.0.0.0" -or $probeHost -eq "::") { $probeHost = "127.0.0.1" }
    $stRes = Invoke-Python -Arguments @($selftest, "--host", $probeHost, "--port", $STUB_PORT)
    $stRes.Output | Select-Object -Last 6 | ForEach-Object {
        Write-Host ("    " + $_) -ForegroundColor DarkGray
    }
}

# ---- 不再由这里启动游戏 ----
# 菜单 [2] 的职责是「把桩起好」，不是「拉起游戏」。
#
# 之前这里会直接 Start-Process MonsterHunterWilds.exe，但那是个陷阱：
# 游戏用的是**原版** steam_api64.dll，直接跑 exe 会走真实 Steam 认证，
# 而 OBT 的 AppID 3065170 已经关服 —— 认证失败后游戏在极早期就崩，
# 桩一个请求都收不到（日志里全是「请求 0」），看起来像桩没生效。
#
# 正确路径是 steamclient 注入模式（菜单 [5] → [2]），它绕过 Steam 认证。
# 所以这里只起桩，然后明确指引用户去 [5] 启动游戏。
if ($game -and -not (Test-Path (Join-Path $game "MonsterHunterWilds.exe"))) {
    Write-Warn2 ("游戏目录里找不到 MonsterHunterWilds.exe: " + $game)
}

Write-Info ""
Write-Head "桩已就绪，下一步"
Write-Info "  **不要**直接双击 MonsterHunterWilds.exe，也不要让它自己启动。"
Write-Info "  游戏必须走 steamclient 注入模式，否则会因 Steam 认证失败而崩溃。"
Write-Info ""
Write-Info "  请回到主菜单，依次执行："
Write-Info "    [5] Steam 伪装  ->  先选 [1] 检查配置"
Write-Info "                     ->  再选 [2] 用 steamclient 模式启动游戏"
Write-Info ""
Write-Info "日志：_b\logs\stub_YYYYMMDD.log   |   _b\logs\ws_*.log"
Write-Info "判断桩是否正常：日志里出现 RAW / HIT 行就说明游戏流量到达了。"
