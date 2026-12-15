param([string]$GameDir)

. (Join-Path $PSScriptRoot "common.ps1")
$P = Get-KitPaths

Write-Head "Steam 伪装（Steam 模拟层）"

$game = Get-GameDir -Override $GameDir -Interactive
if (-not $game) { Write-Err2 "找不到游戏目录"; return }

# --- 两种模式 ---------------------------------------------------------------
# steamclient 模式（推荐，本项目实测走通的路径）：
#   保留游戏原版 steam_api64.dll 不动，由 loader 注入 steamclient64.dll。
#   regular 模式（备选）：直接用 Goldberg 的 steam_api64.dll 替换游戏 DLL，
#   在 MHWilds 上会崩 0xC0000005，仅作其它游戏的通用做法保留。

$scDir    = Join-Path $P.Steam "steamclient_mode"
$scLoader = Join-Path $scDir "steamclient_loader_x64.exe"
$scDll64  = Join-Path $scDir "steamclient64.dll"
$scIni    = Join-Path $scDir "ColdClientLoader.ini"

$payload  = Join-Path $P.Steam "payload\steam_api64.dll"
$manifest = Join-Path $P.Steam "install_manifest.json"
$gameDll  = Join-Path $game "steam_api64.dll"
$origBak  = Join-Path $game "steam_api64.dll.orig"

# steamclient 模式是否就绪（三个必需文件都在）
$scReady = (Test-Path $scLoader) -and (Test-Path $scDll64) -and (Test-Path $scIni)

# regular 模式是否已安装（manifest 存在 = 替换过 DLL）
$regInstalled = Test-Path $manifest

Write-Info ("游戏目录   : " + $game)
Write-Info ""
Write-Info ("[推荐] steamclient 模式 : " + $(if ($scReady) { "就绪" } else { "缺文件" }))
Write-Info ("         目录: " + $scDir)
Write-Info ("[备选] regular 模式     : " + $(if ($regInstalled) { "已安装（DLL 已被替换）" } else { "未安装" }))
Write-Info ("         载荷: " + $(if (Test-Path $payload) { "就绪" } else { "缺失" }))

# 警告：如果 regular 模式装过，说明游戏 DLL 被替换了 —— 这在 MHWilds 上是已知崩溃原因
if ($regInstalled) {
    Write-Warn2 ""
    Write-Warn2 "检测到 regular 模式曾安装（游戏 steam_api64.dll 已被替换）。"
    Write-Warn2 "MHWilds 用替换 DLL 的方式会崩 0xC0000005，请改用 steamclient 模式，"
    Write-Warn2 "并先用下方 [3] 恢复原版 DLL。"
}

if (-not $scReady) {
    Write-Warn2 ""
    Write-Warn2 "steamclient 模式缺少文件，需要自行准备（本项目不分发这些二进制）："
    Write-Info  ("    " + $scDir + "\")
    Write-Info  "      steamclient.dll"
    Write-Info  "      steamclient64.dll"
    Write-Info  "      ColdClientLoader.ini"
    Write-Info  "      steamclient_loader_x32.exe / steamclient_loader_x64.exe"
    Write-Info  "      GameOverlayRenderer.dll / GameOverlayRenderer64.dll（建议一并放入）"
    Write-Info  ""
    Write-Info  "  来源（gse_fork 的 experimental steamclient 构建）："
    Write-Info  "    https://github.com/alex47exe/gse_fork/releases"
    Write-Info  "  解压后把上面这些文件放进 steamclient_mode\ 目录即可。"
    Write-Info  "  详见该目录下的 README.experimental_steamclient.md。"
}

Write-Info ""
Write-Info "  [1] 检查 / 说明 steamclient 模式（推荐）"
Write-Info "  [2] 用 steamclient 模式启动游戏"
Write-Info "  [3] 卸载 regular 模式（恢复原版 steam_api64.dll）"
Write-Info "  [4] 安装 regular 模式（备选，MHWilds 会崩，仅供其它游戏参考）"
Write-Info "  [0] 返回"
Write-Info ""
$sel = Read-Host "  请选择"

switch ($sel) {
    "1" {
        Write-Head "steamclient 模式检查"
        if (-not $scReady) {
            Write-Err2 "缺文件，见上方清单。"
            return
        }
        Write-Ok "loader  : steamclient_loader_x64.exe"
        Write-Ok "dll     : steamclient64.dll"
        Write-Ok "config  : ColdClientLoader.ini"
        Write-Info ""
        Write-Info "当前 ColdClientLoader.ini："
        Get-Content $scIni | ForEach-Object { Write-Host ("    " + $_) -ForegroundColor DarkGray }
        Write-Info ""
        # 核对 ini 里指向的 exe 是否与当前游戏目录一致
        $iniTxt = Get-Content $scIni -Raw
        if ($iniTxt -match '(?m)^\s*Exe\s*=\s*(.+)$') {
            $exePath = $matches[1].Trim()
            $expect  = Join-Path $game "MonsterHunterWilds.exe"
            if ($exePath -ieq $expect) {
                Write-Ok ("Exe 路径与游戏目录一致")
            } else {
                Write-Warn2 ("Exe 指向: " + $exePath)
                Write-Warn2 ("当前游戏: " + $expect)
                Write-Info  "  不一致时需手动改 ColdClientLoader.ini 的 Exe / ExeRunDir。"
            }
        }
    }
    "2" {
        if (-not $scReady) { Write-Err2 "steamclient 模式缺文件，先选 [1] 查看清单。"; return }
        if (Test-GameRunning) { Write-Err2 "游戏已在运行。"; return }
        if (-not (Test-StubRunning)) {
            Write-Warn2 "桩没在运行，游戏会连不上服务器。建议先回主菜单选 [2] 启动。"
            $yn = Read-Host "  仍要启动游戏吗？(y/n)"
            if ($yn -ne "y") { Write-Info "已取消"; return }
        }
        # 用 loader 启动，工作目录必须是 loader 所在目录（它按相对路径找 dll 和 ini）
        Start-Process $scLoader -WorkingDirectory $scDir
        Write-Ok "已通过 steamclient 模式启动游戏"
        Write-Info "注意：steamclient 模式下不要替换游戏的 steam_api64.dll。"
    }
    "3" {
        if (Test-GameRunning) { Write-Err2 "请先完全退出游戏"; return }
        if (-not (Test-Path $origBak)) {
            Write-Info "没有 steam_api64.dll.orig 备份，说明 regular 模式没装过，无需卸载。"
            return
        }
        Copy-Item $origBak $gameDll -Force
        Write-Ok ("已恢复原版 DLL -> " + $gameDll)
        if (Test-Path $manifest) { Remove-Item $manifest -Force -ErrorAction SilentlyContinue }
        $settings = Join-Path $game "steam_settings"
        if (Test-Path $settings) {
            Remove-Item $settings -Recurse -Force -ErrorAction SilentlyContinue
            Write-Info ("已删除 regular 模式配置: " + $settings)
        }
    }
    "4" {
        Write-Warn2 "regular 模式会用 Goldberg 的 steam_api64.dll 替换游戏原版 DLL。"
        Write-Warn2 "在 MHWilds 上这是已知崩溃原因（0xC0000005），不推荐使用。"
        Write-Info  ""
        if (-not (Test-Path $payload)) {
            Write-Warn2 "缺少载荷："
            Write-Info  ("    " + $payload)
            Write-Info  "  从 gse_fork release 取 regular/x64/steam_api64.dll 放到该路径。"
            return
        }
        $yn = Read-Host "  确定要继续吗？(输入 yes 继续)"
        if ($yn -ne "yes") { Write-Info "已取消"; return }
        if (Test-GameRunning) { Write-Err2 "请先完全退出游戏"; return }
        $script = Join-Path $P.Steam "install_emu.ps1"
        & powershell -NoProfile -ExecutionPolicy Bypass -File $script -GameDir $game
    }
    default { Write-Info "已返回" }
}
