param([string]$GameDir, [switch]$InitOnly)

. (Join-Path $PSScriptRoot "common.ps1")
$P = Get-KitPaths

# --- 两种模式 ---------------------------------------------------------------
# steamclient 模式（推荐，本项目实测走通的路径）：
#   保留游戏原版 steam_api64.dll 不动，由 loader 注入 steamclient64.dll。
#   regular 模式（备选）：直接用 Goldberg 的 steam_api64.dll 替换游戏 DLL，
#   在 MHWilds 上会崩 0xC0000005，仅作其它游戏的通用做法保留。

# 共享实现见 common.ps1：Get-SteamClientMode / Initialize-ColdClientIni /
# Initialize-SteamSettings / Start-ScLoader / Get-ScState -GameDir $game。
# 这里只取路径并做局部别名，避免与一键启动入口（launch.ps1）各写一份。
$sc = Get-SteamClientMode
$scDir    = $sc.Dir
$scLoader = $sc.Loader
$scDll64  = $sc.Dll64
$scIni    = $sc.Ini
$scTpl    = $sc.Template

if ($InitOnly) {
    Write-Head "生成 steamclient 配置"
    $game = Get-GameDir -Override $GameDir -Interactive
    if (-not $game) { Write-Err2 "找不到游戏目录"; return }
    if (Initialize-ColdClientIni $game) {
        Write-Ok ("已生成 " + $scIni)
        Write-Info ("  Exe = " + (Join-Path $game "MonsterHunterWilds.exe"))
        Write-Info ("  Dir = " + $game)
    } else {
        Write-Err2 "生成失败"
    }
    return
}

Write-Head "Steam 伪装（Steam 模拟层）"

$game = Get-GameDir -Override $GameDir -Interactive
if (-not $game) { Write-Err2 "找不到游戏目录"; return }

$payload  = Join-Path $P.Steam "payload\steam_api64.dll"
$manifest = Join-Path $P.Steam "install_manifest.json"
$gameDll  = Join-Path $game "steam_api64.dll"
$origBak  = Join-Path $game "steam_api64.dll.orig"

$scState      = Get-ScState -GameDir $game
$scHasBinaries = $scState.HasBinaries
$scReady       = $scState.Ready

# 部署 steam_settings（手柄映射）—— 缺失则自动补，已存在则保留
$ssOk = $false
if ($scHasBinaries) { $ssOk = Initialize-SteamSettings $game }

# regular 模式是否已安装（manifest 存在 = 替换过 DLL）
$regInstalled = Test-Path $manifest

Write-Info ("游戏目录   : " + $game)
Write-Info ""
Write-Info ("[推荐] steamclient 模式 : " + $(if ($scReady) { "就绪" } else { "缺文件" }))
Write-Info ("         目录: " + $scDir)
Write-Info ("         手柄: " + $(if ($ssOk) { "已启用（SteamInput 映射就绪）" } else { "未就绪，手柄可能失灵" }))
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
    Write-Warn2 "steamclient 模式缺少文件（本项目不分发这些二进制，需自行放入）："
    Write-Info  ("    " + $scDir + "\")
    Write-Info  "      steamclient.dll"
    Write-Info  "      steamclient64.dll"
    Write-Info  "      steamclient_loader_x32.exe / steamclient_loader_x64.exe"
    Write-Info  "      GameOverlayRenderer.dll / GameOverlayRenderer64.dll（建议一并放入）"
    Write-Info  "      extra_dlls\steamclient_extra_x32.dll / steamclient_extra_x64.dll"
    Write-Info  ""
    Write-Info  "  来源（gse_fork 的 experimental steamclient 构建）："
    Write-Info  "    https://github.com/alex47exe/gse_fork/releases"
    Write-Info  ""
    Write-Info  "  ==== 复制命令（把 GSE_SRC 改成你解压出来的路径，直接粘贴运行）===="
    Write-Host  ('    $GSE_SRC = "C:\path\to\release\experimental\steamclient"') -ForegroundColor Cyan
    Write-Host  ('    $DST     = "' + $scDir + '"') -ForegroundColor Cyan
    Write-Host   '    Copy-Item "$GSE_SRC\steamclient_loader_x64.exe"  $DST -Force' -ForegroundColor Cyan
    Write-Host   '    Copy-Item "$GSE_SRC\steamclient_loader_x32.exe"  $DST -Force' -ForegroundColor Cyan
    Write-Host   '    Copy-Item "$GSE_SRC\steamclient.dll"             $DST -Force' -ForegroundColor Cyan
    Write-Host   '    Copy-Item "$GSE_SRC\steamclient64.dll"           $DST -Force' -ForegroundColor Cyan
    Write-Host   '    Copy-Item "$GSE_SRC\GameOverlayRenderer.dll"     $DST -Force' -ForegroundColor Cyan
    Write-Host   '    Copy-Item "$GSE_SRC\GameOverlayRenderer64.dll"   $DST -Force' -ForegroundColor Cyan
    Write-Host   '    New-Item -ItemType Directory -Force -Path "$DST\extra_dlls" | Out-Null' -ForegroundColor Cyan
    Write-Host   '    Copy-Item "$GSE_SRC\extra_dlls\*.dll"            "$DST\extra_dlls" -Force' -ForegroundColor Cyan
    Write-Info  ""
    Write-Info  "  复制完回到本菜单选 [1] 复查，会自动生成 ColdClientLoader.ini。"
    Write-Info  "  详见该目录下的 PUT_FILES_HERE.md 与 README.experimental_steamclient.md。"
}

# ---- 子菜单循环 ----
# 检查完不退出：用户通常是「[1] 检查 -> 顺手 [2] 启动」，退出会逼他重进菜单。
# 只有选 [0] 才真正返回主菜单。
$stayInMenu = $true
while ($stayInMenu) {
    Write-Info ""
    Write-Info "  [1] 检查 / 生成配置 steamclient 模式（推荐先做）"
    Write-Info "  [2] 用 steamclient 模式启动游戏"
    Write-Info "  [3] 卸载 regular 模式（恢复原版 steam_api64.dll）"
    Write-Info "  [4] 安装 regular 模式（备选，MHWilds 会崩，仅供其它游戏参考）"
    Write-Info "  [5] 重新生成 ColdClientLoader.ini（游戏目录变了用这个）"
    Write-Info "  [0] 返回主菜单"
    Write-Info ""
    $sel = Read-Host "  请选择"

    switch ($sel) {
        "1" {
            Write-Head "steamclient 模式检查"
            # 现算，不看脚本加载时的旧值：用户可能刚把文件复制进来
            $scState = Get-ScState -GameDir $game
            if (-not $scState.HasBinaries) {
                Write-Err2 "缺文件，见上方清单与复制命令。"
                Write-Info  ("  复查时间: " + (Get-Date -Format "HH:mm:ss") + "（每次检查都会重新扫描目录）")
                Write-Info  "  如果刚刚才复制完，本项仍报缺失，请确认文件确实落在："
                Write-Info  ("    " + $scDir)
                continue
            }
            if (-not (Test-Path $scIni)) {
                if (Initialize-ColdClientIni $game) {
                    Write-Ok ("已自动生成 " + $scIni)
                } else {
                    Write-Err2 "ColdClientLoader.ini 生成失败"
                    continue
                }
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
                    Write-Info  "  用 [5] 可按当前游戏目录重新生成。"
                }
            }
            # 顺便提醒桩的状态：没起桩就启动游戏一定连不上
            Write-Info ""
            if (Test-StubRunning) {
                Write-Ok "桩正在运行，可以直接选 [2] 启动游戏。"
            } else {
                Write-Warn2 "桩没在运行。请先回主菜单选 [2] 起桩，再回来选 [2] 启动游戏。"
            }
            Write-Info ""
            Write-Info "检查完毕，可继续在本菜单操作（选 [2] 启动游戏，选 [0] 返回主菜单）。"
        }
        "2" {
            # 同样现算：不能因为脚本加载时缺文件就一直拒绝启动
            $scState = Get-ScState -GameDir $game
            if (-not $scState.Ready) { Write-Err2 "steamclient 模式缺文件，先选 [1] 查看清单。"; continue }
            if (Test-GameRunning) { Write-Err2 "游戏已在运行。"; continue }
            if (-not (Test-StubRunning)) {
                Write-Warn2 "桩没在运行，游戏会连不上服务器。建议先回主菜单选 [2] 起桩。"
                $yn = Read-Host "  仍要启动游戏吗？(y/n)"
                if ($yn -ne "y") { continue }
            }
            # 用 loader 启动，工作目录必须是 loader 所在目录（它按相对路径找 dll 和 ini）
            if (Start-ScLoader) {
                Write-Ok "已通过 steamclient 模式启动游戏"
                Write-Info "注意：steamclient 模式下不要替换游戏的 steam_api64.dll。"
                Write-Info "验证桩是否收到流量：_b\logs\stub_YYYYMMDD.log 里应出现 RAW / HIT 行。"
            } else {
                Write-Err2 "启动失败，请按上方提示处理。"
            }
        }
        "3" {
            if (Test-GameRunning) { Write-Err2 "请先完全退出游戏"; continue }
            if (-not (Test-Path $origBak)) {
                Write-Info "没有 steam_api64.dll.orig 备份，说明 regular 模式没装过，无需卸载。"
                continue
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
                continue
            }
            $yn = Read-Host "  确定要继续吗？(输入 yes 继续)"
            if ($yn -ne "yes") { Write-Info "已取消"; continue }
            if (Test-GameRunning) { Write-Err2 "请先完全退出游戏"; continue }
            $script = Join-Path $P.Steam "install_emu.ps1"
            & powershell -NoProfile -ExecutionPolicy Bypass -File $script -GameDir $game
        }
        "5" {
            if (Initialize-ColdClientIni $game) {
                Write-Ok ("已重新生成 " + $scIni)
                Write-Info ("  Exe = " + (Join-Path $game "MonsterHunterWilds.exe"))
            } else {
                Write-Err2 "生成失败"
            }
        }
        "0" { $stayInMenu = $false }
        default { Write-Info "无效选项，请重新选择。" }
    }
}
