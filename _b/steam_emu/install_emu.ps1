# 安装 Goldberg Steam 模拟层 —— regular 模式（替换 steam_api64.dll）
#
# ⚠️ 本模式在 MHWilds 上会崩 0xC0000005，不推荐使用。
#    推荐用 steamclient 注入模式（_b\steam_emu\steamclient_mode\），
#    它保留游戏原版 steam_api64.dll 不动。见 README「脱离 Steam 启动」。
#    本脚本保留仅供其它游戏参考。
#
# 用途：官方 OBT 关服 + Steam 不再允许启动时，让游戏以为自己在 Steam 环境里
#
# 前提：
#   1) 先把 Goldberg 的 steam_api64.dll 放到 payload\steam_api64.dll
#      （从 https://github.com/alex47exe/gse_fork 的 regular 构建解压）
#   2) 完全退出游戏 和 Steam 客户端（DLL 被占用时无法替换）
#
# 用法（管理员 PowerShell）：
#   powershell -ExecutionPolicy Bypass -File _b\steam_emu\install_emu.ps1
#   powershell -ExecutionPolicy Bypass -File _b\steam_emu\install_emu.ps1 -GameDir "E:\...\MonsterHunterWildsBetatest"
#   powershell -ExecutionPolicy Bypass -File _b\steam_emu\install_emu.ps1 -Force   # 跳过确认

param(
    [string]$GameDir = "E:\SteamLibrary\steamapps\common\MonsterHunterWildsBetatest",
    [string]$AppId = "3065170",
    [switch]$Force
)

$ErrorActionPreference = "Stop"
$here = $PSScriptRoot
$dll  = Join-Path $GameDir "steam_api64.dll"
$bak  = Join-Path $GameDir "steam_api64.dll.orig"
$payload = Join-Path $here "payload\steam_api64.dll"

Write-Host "=== Goldberg Steam 模拟层安装（regular 模式：替换 DLL）===" -ForegroundColor Cyan
Write-Host "  注意：本模式在 MHWilds 上会崩 0xC0000005，推荐用 steamclient 模式。" -ForegroundColor Yellow
Write-Host ("  游戏目录: " + $GameDir)
Write-Host ("  AppID   : " + $AppId)

# 0) 二次确认（除非 -Force）
if (-not $Force) {
    Write-Host ""
    Write-Host "  即将用模拟层替换游戏原版 steam_api64.dll。" -ForegroundColor Yellow
    Write-Host "  原 DLL 会备份为 steam_api64.dll.orig，可用 uninstall_emu.ps1 恢复。" -ForegroundColor Yellow
    $yn = Read-Host "  确定继续吗？(输入 yes 继续)"
    if ($yn -ne "yes") {
        Write-Host "  已取消。" -ForegroundColor Yellow
        exit 0
    }
}

# 1) 进程检查
if (Get-Process MonsterHunterWilds -ErrorAction SilentlyContinue) {
    Write-Host "  游戏正在运行，请先完全退出。" -ForegroundColor Red
    exit 2
}
if (Get-Process steam -ErrorAction SilentlyContinue) {
    Write-Host "  Steam 客户端正在运行，它会占用 steam_api64.dll。" -ForegroundColor Yellow
    Write-Host "  请先退出 Steam（托盘图标 → 退出），或确认已关闭后加 -Force 继续。" -ForegroundColor Yellow
    if (-not $Force) { exit 2 }
}

# 2) 载荷检查
if (-not (Test-Path $payload)) {
    Write-Host ("  缺少模拟层 DLL：" + $payload) -ForegroundColor Red
    Write-Host "  从 gse_fork 的 regular 构建取 steam_api64.dll 放到该路径后重试。" -ForegroundColor Yellow
    exit 3
}

# 3) 备份原始 DLL（只备份一次，避免把模拟层覆盖到备份里）
if (-not (Test-Path $bak)) {
    Copy-Item $dll $bak -Force
    Write-Host ("  已备份原始 DLL -> " + $bak) -ForegroundColor Green
} else {
    Write-Host ("  原始 DLL 备份已存在，跳过：" + $bak)
}

# 4) 替换
Copy-Item $payload $dll -Force
Write-Host ("  已安装模拟层 -> " + $dll) -ForegroundColor Green

# 5) steam_appid.txt
$appidFile = Join-Path $GameDir "steam_appid.txt"
[System.IO.File]::WriteAllText($appidFile, $AppId, (New-Object System.Text.UTF8Encoding($false)))
Write-Host ("  已写入 " + $appidFile + " = " + $AppId)

# 6) steam_settings（模拟层的本地配置）
$settings = Join-Path $GameDir "steam_settings"
New-Item -ItemType Directory -Force -Path $settings | Out-Null

# 固定一个 SteamID，避免每次运行随机导致存档路径变化
$sid = "76561199641041832"     # 脱敏示例值，可改成任意合法 SteamID64
[System.IO.File]::WriteAllText((Join-Path $settings "force_steamid.txt"), $sid, (New-Object System.Text.UTF8Encoding($false)))
[System.IO.File]::WriteAllText((Join-Path $settings "force_account_name.txt"), "OfflineHunter", (New-Object System.Text.UTF8Encoding($false)))
[System.IO.File]::WriteAllText((Join-Path $settings "force_language.txt"), "schinese", (New-Object System.Text.UTF8Encoding($false)))
# 离线模式：不尝试联网
[System.IO.File]::WriteAllText((Join-Path $settings "offline.txt"), "1", (New-Object System.Text.UTF8Encoding($false)))
# 关闭 Steam Overlay，避免与 REFramework 的 D3D12 hook 冲突
[System.IO.File]::WriteAllText((Join-Path $settings "disable_overlay.txt"), "1", (New-Object System.Text.UTF8Encoding($false)))

Write-Host ("  已生成本地配置：" + $settings)
Write-Host "    force_steamid.txt / force_account_name.txt / force_language.txt"
Write-Host "    offline.txt / disable_overlay.txt"

# 7) 安装清单
$manifest = @{
    installed_at = (Get-Date -Format "yyyy-MM-dd HH:mm:ss")
    game_dir     = $GameDir
    app_id       = $AppId
    dll_backup   = $bak
    payload_from = $payload
} | ConvertTo-Json
[System.IO.File]::WriteAllText((Join-Path $here "install_manifest.json"), $manifest, (New-Object System.Text.UTF8Encoding($false)))

Write-Host "`n完成。现在可以不启动 Steam，直接运行：" -ForegroundColor Green
Write-Host ("  " + (Join-Path $GameDir "MonsterHunterWilds.exe"))
Write-Host "`n回滚：powershell -ExecutionPolicy Bypass -File `"$here\uninstall_emu.ps1`"" -ForegroundColor DarkGray
