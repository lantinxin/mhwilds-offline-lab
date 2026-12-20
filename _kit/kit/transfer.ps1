param(
    [switch]$Status,
    [switch]$Steam2Gse,
    [switch]$Gse2Steam,
    [switch]$DryRun
)

# 存档转换（Steam 在线期 <-> GSE 离线工具包）
#
# 背景：两侧存档都是 RE Engine 的 DSSS 容器，结构完全相同，唯一差别是
# Mandarin 加密密钥绑定写档账号的 SteamID：
#   Steam 在线期 : <Steam>\userdata\<SteamID32>\3065170\remote\win64_save\
#                  密钥 = 目录名 + 76561197960265728
#   GSE 离线工具包: %APPDATA%\GSE Saves\3065170\remote\win64_save\
#                  密钥 = configs.user.ini 的 account_steamid（每台机器相同）
# 所以「转换」= 用源 ID 解密 -> 用目标 ID 重新加密，不改动存档内部结构。
#
# 真正的加解密由 _b\transfer\save_convert.py 完成（子进程调用）。
# 该目录下的 save_codec.py 是独立的 GNU GPL-3.0 组件，见 LICENSE-GPL-3.0.txt。

. (Join-Path $PSScriptRoot "common.ps1")
$P = Get-KitPaths

Write-Head "存档转换"

$convPy = Join-Path $P.Core "transfer\save_convert.py"
if (-not (Test-Path $convPy)) {
    Write-Err2 ("缺少 " + $convPy)
    Write-Info "  本功能需要 _b\transfer\ 下的组件（save_convert.py / save_codec.py）。"
    return
}

$pyExe = Get-PythonExe
if (-not $pyExe) {
    Write-Err2 "找不到可用的 python"
    Get-PythonNotFoundHelp | ForEach-Object { Write-Host ("    " + $_) -ForegroundColor Yellow }
    return
}

function Invoke-Conv {
    param([string[]]$Arguments)
    $r = Invoke-Native -Exe $pyExe -Arguments (@("-X", "utf8", $convPy) + $Arguments) `
                       -Env @{ "PYTHONIOENCODING" = "utf-8"; "PYTHONUTF8" = "1" }
    foreach ($line in $r.Output) { Write-Host $line }
    return $r.ExitCode
}

# ---- 前置检查：游戏在跑时绝不能改存档 ----
if (Test-GameRunning) {
    Write-Err2 "游戏正在运行，请先完全退出《怪物猎人：荒野》再操作。"
    Write-Info "  存档在游戏运行期间被覆盖，退出时会被内存中的状态写回，导致改动丢失或存档损坏。"
    return
}

# ---- 只显示状态 ----
if ($Status -or ((-not $Steam2Gse) -and (-not $Gse2Steam))) {
    [void](Invoke-Conv @("status"))
    if (-not $Status) {
        Write-Info ""
        Write-Head "怎么用"
        Write-Info "  回到主菜单选 [9] 存档转换，按提示选择方向。"
        Write-Info "  或者直接带参数运行："
        Write-Info ('    powershell -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" -Steam2Gse')
        Write-Info ('    powershell -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" -Gse2Steam')
        Write-Info "  加 -DryRun 只预览不写入。"
    }
    return
}

# ---- 确定方向 ----
$dir = if ($Steam2Gse) { "steam2gse" } else { "gse2steam" }
$dirText = if ($Steam2Gse) { "Steam 在线期  ->  GSE 离线工具包" } else { "GSE 离线工具包  ->  Steam 在线期" }

Write-Info ("方向: " + $dirText)
Write-Info ""
Write-Info "说明：只更换存档的加密密钥，不改动存档内容；转换前会自动备份目标侧的现有存档。"
Write-Info ""

# 先跑一次试运行，让用户看清会动哪些文件
Write-Info "--- 预览 ---"
$args = @("convert", "--direction", $dir, "--dry-run")
$code = Invoke-Conv $args
if ($code -eq 5) {
    Write-Err2 "两侧存档结构不兼容，已拒绝转换（避免把存档改成游戏读不出来的样子）。"
    Write-Info ""
    Write-Info "  换密钥只改加密身份，不改存档结构。在线期（OBT 早期）的存档结构"
    Write-Info "  比当前版本旧，即使密钥换对了，游戏也会报 CSE-00200-0-0。"
    Write-Info ""
    Write-Info "  可选做法："
    Write-Info "    1) 用同一代游戏重新在线玩一次再导出（结构才会一致）"
    Write-Info "    2) 保持目标侧存档不动；若已被覆盖，从 _backup 目录还原"
    return
}
if ($code -ne 0) {
    Write-Err2 ("预览失败（退出码 " + $code + "）")
    Write-Info "  常见原因：某一侧还没有存档。先按主菜单 [5] 用 steamclient 模式启动过一次游戏。"
    return
}

if ($DryRun) {
    Write-Info ""
    Write-Ok "试运行完成，未写入任何文件。"
    return
}

Write-Info ""
$ans = Read-Host "  确认执行转换？(y/N)"
if ($ans -notmatch '^[yY]') {
    Write-Info "已取消。"
    return
}

Write-Info ""
Write-Info "--- 执行 ---"
$code = Invoke-Conv @("convert", "--direction", $dir)
if ($code -ne 0) {
    Write-Err2 ("转换失败（退出码 " + $code + "）")
    switch ($code) {
        2 { Write-Info "  找不到源或目标存档目录。" }
        3 { Write-Info "  无法确定 SteamID。可用 --dst-steamid 手动指定。" }
        4 { Write-Info "  解密失败：存档不属于预期账号，或文件已损坏。" }
        default { Write-Info "  详见上方输出。" }
    }
    return
}

Write-Info ""
Write-Ok "转换完成。"
Write-Info "  备份目录: _backup\saves-convert-*（转换前目标侧的存档副本）"
Write-Info "  下一步：回主菜单选 [5] -> [2] 用 steamclient 模式启动游戏，进游戏确认角色与装备。"
