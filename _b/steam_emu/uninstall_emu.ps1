# 卸载 Goldberg Steam 模拟层，恢复原始 steam_api64.dll
#
# 用法（管理员 PowerShell）：
#   powershell -ExecutionPolicy Bypass -File _b\steam_emu\uninstall_emu.ps1

param(
    [string]$GameDir = "E:\SteamLibrary\steamapps\common\MonsterHunterWildsBetatest",
    [switch]$KeepSettings
)

$ErrorActionPreference = "Stop"
$here = $PSScriptRoot
$dll  = Join-Path $GameDir "steam_api64.dll"
$bak  = Join-Path $GameDir "steam_api64.dll.orig"

Write-Host "=== Goldberg Steam 模拟层卸载 ===" -ForegroundColor Cyan

if (Get-Process MonsterHunterWilds -ErrorAction SilentlyContinue) {
    Write-Host "  游戏正在运行，请先完全退出。" -ForegroundColor Red
    exit 2
}

if (-not (Test-Path $bak)) {
    Write-Host ("  找不到原始 DLL 备份：" + $bak) -ForegroundColor Red
    Write-Host "  可能从未安装过模拟层，或备份被删除。" -ForegroundColor Yellow
    exit 3
}

Copy-Item $bak $dll -Force
Write-Host ("  已恢复原始 DLL -> " + $dll) -ForegroundColor Green

if (-not $KeepSettings) {
    $settings = Join-Path $GameDir "steam_settings"
    if (Test-Path $settings) {
        Remove-Item $settings -Recurse -Force
        Write-Host ("  已删除模拟层配置：" + $settings)
    }
}

Write-Host "完成。现在游戏会重新使用真实的 steam_api64.dll（需要 Steam 客户端运行）。" -ForegroundColor Green
