param([string]$GameDir)

# 一键启动：给「启动游戏.cmd / Launch Game.cmd」用。
# 做的事：安装状态检查 -> 起桩（没起才起）-> 校正 loader 配置 -> 用 steamclient 模式启动游戏。
# 与菜单的区别：菜单把「起桩」和「启动游戏」拆成 [2] 和 [5]->[2] 两步，这里合成一步。
# 前置条件与菜单完全一致：必须先做一次 [1] 一键安装，否则直接拒绝启动并说明原因。

. (Join-Path $PSScriptRoot "common.ps1")
$P = Get-KitPaths

Write-Head "一键启动（离线工具包）"

# ---- 1. 前置：是否已经「一键安装」过 ----
$caOk    = Test-CaInstalled
$hostsOk = Test-HostsConfigured

if ((-not $caOk) -or (-not $hostsOk)) {
    Write-Err2 "还没有完成安装，现在不能启动游戏。"
    Write-Info ""
    Write-Info "  本工具必须先做一次「一键安装」，它会："
    Write-Info "    1) 生成本地证书，并把根证书装进当前用户的信任列表（不弹 UAC）"
    Write-Info "    2) 把游戏用到的域名在 hosts 里指向本机（弹一次 UAC）"
    Write-Info "    3) 检查 Python 依赖（msgpack / h2 / cryptography）"
    Write-Info ""
    Write-Info "  做法：双击本目录下的 Start.cmd，选 [1] 一键安装，装完再双击本快捷方式。"
    Write-Info ""
    Write-Info ("  当前状态：根证书 " + $(if ($caOk) { "已安装" } else { "未安装" }) +
                "  |  hosts " + $(if ($hostsOk) { "已配置" } else { "未配置" }))
    Write-Info ""
    Write-Info "  只想还原系统（停桩 / 移除 hosts / 卸证书）：Start.cmd 选 [7] 卸载。"
    exit 2
}

Write-Ok "安装状态正常（根证书已安装，hosts 已配置）"

# ---- 2. 前置：Python 可用（桩是 Python 进程）----
$pyExe = Get-PythonExe
if (-not $pyExe) {
    Write-Err2 "找不到可用的 Python 解释器，桩起不来，游戏也就连不上。"
    Get-PythonNotFoundHelp | ForEach-Object { Write-Host ("    " + $_) -ForegroundColor Yellow }
    exit 3
}

# ---- 3. 前置：游戏目录 ----
$game = Get-GameDir -Override $GameDir -Interactive
if (-not $game) {
    Write-Err2 "找不到游戏目录（目录里需要有 MonsterHunterWilds.exe）。"
    Write-Info  "  还没下载游戏？见 README 的「获取游戏本体」（download_depot）。"
    Write-Info  "  也可以带参数指定，路径填到含 exe 的那一层："
    Write-Info  ("    powershell -ExecutionPolicy Bypass -File `"" +
                 (Join-Path $P.Kit "kit\launch.ps1") + "`" -GameDir <游戏目录>")
    exit 4
}
Write-Info ("游戏目录 : " + $game)

# ---- 4. 前置：steamclient 模拟层文件 ----
$sc      = Get-SteamClientMode
$scState = Get-ScState -GameDir $game
if (-not $scState.HasBinaries) {
    Write-Err2 "steamclient 模拟层缺文件，无法启动。"
    Write-Info  ("  应放在：" + $sc.Dir + "\")
    Write-Info  "    steamclient.dll   steamclient64.dll"
    Write-Info  "    steamclient_loader_x32.exe   steamclient_loader_x64.exe"
    Write-Info  "    GameOverlayRenderer.dll   GameOverlayRenderer64.dll"
    Write-Info  "    extra_dlls\steamclient_extra_x32.dll   extra_dlls\steamclient_extra_x64.dll"
    Write-Info  ""
    Write-Info  "  来源：https://github.com/alex47exe/gse_fork/releases （experimental steamclient 构建）"
    Write-Info  "  该目录下的 PUT_FILES_HERE.md 里有现成的复制命令。"
    exit 5
}
if (-not $scState.Ready) {
    Write-Err2 ("ColdClientLoader.ini 生成失败，请检查目录是否可写：" + $sc.Dir)
    exit 5
}

# ---- 5. 已经在跑就不重复启动 ----
if (Test-GameRunning) {
    Write-Warn2 "游戏已经在运行，不需要再启动一次。"
    Write-Info  "  如果卡在登录，先看日志：_b\logs\stub_YYYYMMDD.log 是否出现 RAW / HIT 行。"
    exit 0
}

# ---- 6. 起桩（没起才起）----
if (Test-StubRunning) {
    Write-Ok ("桩已在运行（PID " + (Get-StubPid) + "），跳过启动步骤")
} else {
    Write-Info "桩没在运行，正在启动 ..."
    $r = Start-StubServer
    if (-not $r.Ok) {
        Write-Err2 ("起桩失败：" + $r.Error)
        Write-Info  "  常见原因：443 端口被占用（steamcommunity_302 / 加速器 / 本地代理）。"
        Write-Info  "  处理办法其一："
        Write-Info  "    1) 退出占用 443 的程序后重试"
        Write-Info  "    2) 把 _b\stub\bind.conf 改成 127.0.0.2 443，回 Start.cmd 重跑一次 [1]，再试"
        Write-Info  "  详细排错：docs\排错.md（443 端口 / 桩起不来）"
        $errFile = Join-Path $P.Logs "server.err"
        if (Test-Path $errFile) {
            Write-Info ""
            Write-Info "  桩的错误输出（最后 5 行）："
            Get-Content $errFile -Tail 5 | ForEach-Object { Write-Host ("    " + $_) -ForegroundColor Red }
        }
        exit 6
    }
    Write-Ok ("桩已启动 PID " + $r.Pid + "  监听 " + (Get-StubAddress))
}

# ---- 7. 按当前游戏目录校正 loader 配置 ----
# ini 里的 Exe 指向旧目录（换过游戏位置、或刚拷过 gse_fork 原版模板）时，loader 会找不到游戏，
# 表现是双击后毫无反应，很容易被误判成「桩坏了」。所以每次启动前核对一次。
$iniOk = $false
if (Test-Path $sc.Ini) {
    $iniTxt = Get-Content $sc.Ini -Raw
    if ($iniTxt -match '(?m)^\s*Exe\s*=\s*(.+)$') {
        $exePath = $matches[1].Trim()
        if ($exePath -ieq (Join-Path $game "MonsterHunterWilds.exe")) { $iniOk = $true }
    }
}
if (-not $iniOk) {
    Write-Info "按当前游戏目录重新生成 ColdClientLoader.ini ..."
    if (Initialize-ColdClientIni $game) {
        Write-Ok "已更新 ColdClientLoader.ini"
    } else {
        Write-Err2 "ColdClientLoader.ini 生成失败"
        exit 5
    }
}

# 手柄映射（SteamInput）—— 缺失则自动补，已存在则保留
[void](Initialize-SteamSettings $game)

# ---- 8. 启动游戏 ----
Write-Info ""
if (-not (Start-ScLoader)) {
    Write-Err2 "启动失败，请按上方提示处理。"
    exit 7
}

Write-Ok "已用 steamclient 模式启动游戏"
Write-Info ""
Write-Info "  注意：不要直接双击 MonsterHunterWilds.exe —— 它会走真实 Steam 认证，"
Write-Info "  而 OBT 的 AppId 3065170 已关服，会在极早期崩溃。"
Write-Info ""
Write-Info "  判断桩是否收到流量：_b\logs\stub_YYYYMMDD.log 里出现 RAW / HIT 行即正常。"
Write-Info "  想关桩：Start.cmd 选 [3] 停止。"
exit 0
