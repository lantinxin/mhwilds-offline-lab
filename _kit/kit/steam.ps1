param([string]$GameDir, [switch]$InitOnly)

. (Join-Path $PSScriptRoot "common.ps1")
$P = Get-KitPaths

# --- 两种模式 ---------------------------------------------------------------
# steamclient 模式（推荐，本项目实测走通的路径）：
#   保留游戏原版 steam_api64.dll 不动，由 loader 注入 steamclient64.dll。
#   regular 模式（备选）：直接用 Goldberg 的 steam_api64.dll 替换游戏 DLL，
#   在 MHWilds 上会崩 0xC0000005，仅作其它游戏的通用做法保留。

$scDir    = Join-Path $P.Steam "steamclient_mode"
$scLoader = Join-Path $scDir "steamclient_loader_x64.exe"
$scDll64  = Join-Path $scDir "steamclient64.dll"
$scIni    = Join-Path $scDir "ColdClientLoader.ini"
$scTpl    = Join-Path $scDir "ColdClientLoader.ini.template"

# 生成 ColdClientLoader.ini（用模板 + 当前游戏路径）
# 返回 $true 表示 ini 已就绪
function Initialize-ColdClientIni([string]$gameDir) {
    if (-not (Test-Path $scTpl)) {
        # 没有模板时退化为内置内容，保证新机器也能生成
        $tplText = @"
[SteamClient]
Exe=__GAME_EXE__
ExeRunDir=__GAME_DIR__
ExeCommandLine=
AppId=3065170
SteamClientDll=steamclient.dll
SteamClient64Dll=steamclient64.dll

[Injection]
ForceInjectSteamClient=0
ForceInjectGameOverlayRenderer=0
DllsToInjectFolder=
IgnoreInjectionError=1
IgnoreLoaderArchDifference=0

[Persistence]
Mode=0

[Debug]
ResumeByDebugger=0
"@
    } else {
        $tplText = Get-Content $scTpl -Raw
    }

    $exe  = Join-Path $gameDir "MonsterHunterWilds.exe"
    $text = $tplText -replace '__GAME_EXE__', $exe -replace '__GAME_DIR__', $gameDir
    # loader 对 ANSI/ASCII 最稳，路径里中文用默认编码也能被读
    Set-Content -Path $scIni -Value $text -Encoding Default
    return (Test-Path $scIni)
}

# 部署 steam_settings（含 SteamInput 手柄映射）
#
# 为什么必须放在 steamclient64.dll 旁边而不是游戏目录：
#   gse_fork 的 Local_Storage::get_game_settings_path() = get_program_path() + "steam_settings\"
#   get_full_program_path() 只认 GseAppPath 环境变量，而 ColdClientLoader 不设置它，
#   于是回退到 get_full_lib_path()（steamclient64.dll 自身路径）的父目录。
#   放在游戏目录完全无效 —— 这是手柄失灵的根因。
#
# 手柄为什么需要它：
#   Steam_Controller 构造时 disabled = !enabled && action_handles.empty()
#   action_handles 来自 steam_settings\controller\*.txt
#   两者都缺 -> disabled=true -> GetConnectedControllers() 返回 0 -> 手柄完全无响应
function Initialize-SteamSettings([string]$gameDir) {
    $dst = Join-Path $scDir "steam_settings"
    $dstCtrl = Join-Path $dst "controller"
    $srcTpl = Join-Path $scDir "steam_settings.template"

    if (-not (Test-Path $dstCtrl)) {
        New-Item -ItemType Directory -Force -Path $dstCtrl | Out-Null
    }

    # 1) 动作集映射：优先用模板，缺失时用内置内容兜底
    $dstCtrlFile = Join-Path $dstCtrl "controls.txt"
    if (Test-Path $dstCtrlFile) {
        Write-Info "  controller\controls.txt 已存在，保留不覆盖"
    } else {
        $srcCtrlFile = Join-Path $srcTpl "controller\controls.txt"
        if (Test-Path $srcCtrlFile) {
            Copy-Item $srcCtrlFile $dstCtrlFile -Force
        } else {
            $builtin = @"
AxisL=LJOY=joystick_move
AxisR=RJOY=joystick_camera
AnalogL=LTRIGGER=trigger
AnalogR=RTRIGGER=trigger
RDown=A
RRight=B
RLeft=X
RUp=Y
LUp=DUP
LDown=DDOWN
LRight=DRIGHT
LLeft=DLEFT
LStickPush=LSTICK
RStickPush=RSTICK
LTrigTop=LBUMPER
RTrigTop=RBUMPER
CLeft=BACK
CRight=START
"@
            Set-Content -Path $dstCtrlFile -Value $builtin -Encoding UTF8
        }
        Write-Ok "  已写入 controller\controls.txt"
    }

    # 2) configs.app.ini：必须含 steam_input=1
    $dstIni = Join-Path $dst "configs.app.ini"
    if (-not (Test-Path $dstIni)) {
        $srcIni = Join-Path $srcTpl "configs.app.ini"
        if (Test-Path $srcIni) {
            Copy-Item $srcIni $dstIni -Force
        } else {
            Set-Content -Path $dstIni -Encoding UTF8 -Value @"
[app::controller]
steam_input=1
type=

[app::general]
is_beta_branch=0
branch_name=public
"@
        }
        Write-Ok "  已写入 configs.app.ini (steam_input=1)"
    } elseif (-not (Select-String -Path $dstIni -Pattern '^\s*steam_input\s*=\s*1' -Quiet)) {
        Write-Warn2 "  configs.app.ini 存在但未启用 steam_input=1，手柄会失灵"
        Write-Info  ("  请手动在该文件 [app::controller] 段加入: steam_input=1")
    } else {
        Write-Info "  configs.app.ini 已启用 steam_input，保留不覆盖"
    }

    # 3) steam_appid.txt（loader 从这里读 AppId）
    $appidFile = Join-Path $dst "steam_appid.txt"
    if (-not (Test-Path $appidFile)) {
        Set-Content -Path $appidFile -Value "3065170" -NoNewline -Encoding ASCII
        Write-Ok "  已写入 steam_appid.txt"
    }

    return ((Test-Path $dstCtrlFile) -and (Test-Path $dstIni))
}

# 启动 steamclient_loader_x64.exe，处理 SmartScreen / MOTW 拦截
#
# 背景：从 GitHub 下载的 ZIP 解压后，其中的 .exe 会带 Zone.Identifier 备用数据流
# （Mark of the Web，ZoneId=3 表示来自 Internet）。这种文件被启动时 Windows 会走
# SmartScreen 校验，未签名程序会被拦下，Start-Process 直接抛出：
#   "This command cannot be run due to the error: The operation was canceled by the user."
# 对应 Win32 错误码 ERROR_CANCELLED (1223)。实测可 100% 复现。
#
# loader 的清单是 asInvoker（不需要提权），所以这不是 UAC 问题，Unblock 即可。
# 处理顺序：
#   1) 先解除 MOTW（Unblock-File），这是根治
#   2) 仍失败则回退到 cmd /c 启动（cmd 不经过 SmartScreen 的 shell 执行路径）
#   3) 再失败则给出可操作的手动指引
function Start-ScLoader {
    if (-not (Test-Path $scLoader)) {
        Write-Err2 ("找不到 loader: " + $scLoader)
        return $false
    }

    # 1) 解除 Mark of the Web。Unblock-File 对无 MOTW 的文件是无害的。
    $unblocked = $false
    try {
        $hasMotw = $null -ne (Get-Item $scLoader -Stream Zone.Identifier -ErrorAction SilentlyContinue)
        if ($hasMotw) {
            Unblock-File -Path $scLoader -ErrorAction Stop
            Write-Ok "已解除 loader 的网络来源标记（SmartScreen 拦截原因）"
            $unblocked = $true
        }
    } catch {
        Write-Warn2 "解除网络来源标记失败，将尝试回退启动方式。"
    }

    # 2) 正常启动
    try {
        Start-Process $scLoader -WorkingDirectory $scDir -ErrorAction Stop
        return $true
    } catch {
        $msg = $_.Exception.Message
        Write-Warn2 ("直接启动失败：" + $msg)

        # 3) 回退：经 cmd 启动。cmd 的 CreateProcess 路径不触发 SmartScreen 拦截。
        try {
            Start-Process -FilePath "cmd.exe" `
                          -ArgumentList ("/c `"" + $scLoader + "`"") `
                          -WorkingDirectory $scDir -ErrorAction Stop
            Write-Ok "已通过 cmd 回退方式启动"
            return $true
        } catch {
            Write-Err2 ("回退启动也失败：" + $_.Exception.Message)
        }
    }

    # 4) 都失败时给出可操作指引，而不是只抛一个英文错误
    Write-Info ""
    Write-Warn2 "可能是 Windows SmartScreen 拦截了未签名的 loader。请手动处理其一："
    Write-Info  ("  1) 解除标记后重试：")
    Write-Info  ("     Unblock-File '" + $scLoader + "'")
    Write-Info  ("  2) 资源管理器里右键 loader -> 属性 -> 勾选「解除锁定」-> 确定")
    Write-Info  ("  3) 直接双击运行：")
    Write-Info  ("     " + $scLoader)
    Write-Info  ("     （工作目录必须是 " + $scDir + "）")
    if ($unblocked) {
        Write-Info "  已解除过标记仍失败，可能是杀毒软件拦截，请查看其隔离记录。"
    }
    return $false
}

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

# steamclient 模式就绪判断：loader + dll 必须有，ini 可以现生成
#
# ⚠ 必须每次现算，不能只在脚本加载时算一次。
# 真实反馈：用户「复制文件到目录 → 回菜单选 [1] 检查」仍报缺文件，
# 必须退出脚本重进才正常。原因就是这里把结果缓存进了变量：
# 脚本一进来就求值一次，之后菜单循环里 [1]/[2] 一直用这个旧值，
# 用户中途补的文件在本次会话里永远看不到。
# 所以下面三处一律走 Get-ScState 实时重算。
function Get-ScState {
    $hasBinaries = (Test-Path $scLoader) -and (Test-Path $scDll64)
    if ($hasBinaries -and -not (Test-Path $scIni)) {
        [void](Initialize-ColdClientIni $game)
    }
    return @{
        HasBinaries = $hasBinaries
        Ready       = $hasBinaries -and (Test-Path $scIni)
    }
}

$scState      = Get-ScState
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
            $scState = Get-ScState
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
            $scState = Get-ScState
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
