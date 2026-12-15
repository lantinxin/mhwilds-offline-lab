param(
    [string]$GameDir,
    [switch]$Online,
    [switch]$NoLaunch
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
    python $mk 2>&1 | Select-Object -Last 3 | ForEach-Object {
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

$proc = Start-Process -FilePath "python" -ArgumentList $args -WindowStyle Hidden `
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
    python $selftest --host $probeHost --port $STUB_PORT 2>&1 | Select-Object -Last 6 | ForEach-Object {
        Write-Host ("    " + $_) -ForegroundColor DarkGray
    }
}

# ---- 启动游戏 ----
if ($NoLaunch) { Write-Info "已跳过启动游戏（-NoLaunch）"; return }
if (-not $game) { return }

if (Test-GameRunning) {
    Write-Warn2 "游戏已经在运行，跳过启动。"
} else {
    $exe = Join-Path $game "MonsterHunterWilds.exe"
    if (Test-Path $exe) {
        Write-Info ("启动游戏：" + $exe)
        Start-Process -FilePath $exe -WorkingDirectory $game | Out-Null
        Write-Ok "已拉起游戏进程"
    } else {
        Write-Err2 ("找不到 " + $exe)
    }
}

Write-Info ""
Write-Info "日志：_b\logs\server.out   |   _b\logs\ws_*.log"
Write-Info "游戏内按 Insert 打开 REFramework 菜单。"
