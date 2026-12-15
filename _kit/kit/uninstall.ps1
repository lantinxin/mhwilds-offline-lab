param([switch]$All)

. (Join-Path $PSScriptRoot "common.ps1")
$P = Get-KitPaths

Write-Head "卸载"
Write-Info "  这会把系统恢复到使用本工具之前的状态："
Write-Info "    1) 停止服务桩"
Write-Info "    2) 移除 hosts 重定向（需管理员，会弹 UAC）"
Write-Info "    3) 卸载根证书"
Write-Info "    4) 可选：卸载 Steam 伪装层"
Write-Info ""
$yn = Read-Host "  确认继续？输入 YES"
if ($yn -ne "YES") { Write-Info "已取消"; return }

# ---- 1. 停桩 ----
Write-Info ""
Write-Info "[1/4] 停止服务桩"
$sp = Get-StubPid
if ($sp) { Stop-Process -Id $sp -Force -ErrorAction SilentlyContinue; Write-Ok ("已停止 PID " + $sp) }
else { Write-Info "未运行" }

# ---- 2. hosts ----
Write-Info ""
Write-Info "[2/4] 移除 hosts 重定向"
if (Test-HostsConfigured) {
    $hs = Join-Path $P.Tools "uninstall_hosts.ps1"
    try {
        Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',"`"$hs`"" -Wait -ErrorAction Stop
        Start-Sleep -Seconds 1
        if (Test-HostsConfigured) { Write-Err2 "仍存在标记块，请手动运行 uninstall_hosts.ps1" }
        else { Write-Ok "已移除" }
    } catch {
        Write-Err2 ("UAC 被拒绝：" + $_.Exception.Message)
        Write-Info  ("手动执行: powershell -ExecutionPolicy Bypass -File `"" + $hs + "`"")
    }
} else { Write-Info "本来就没有配置" }

# ---- 3. CA ----
Write-Info ""
Write-Info "[3/4] 卸载根证书"
if (Test-CaInstalled) {
    $stores = Get-CaStores
    Write-Info ("检测到 CA 存在于: " + ($stores -join ", "))
    $ca = Join-Path $P.Tools "uninstall_ca.ps1"

    # 清理 LocalMachine\Root 需要管理员权限，必须提权执行，
    # 否则会「删了 CurrentUser 但 LocalMachine 还在」，表现为卸载后仍报残留。
    if (Test-Admin) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File $ca
    } else {
        Write-Warn2 "需要管理员权限清理 LocalMachine\Root，稍后弹 UAC，请点「是」"
        Start-Sleep -Milliseconds 600
        try {
            Start-Process powershell -Verb RunAs -Wait -ErrorAction Stop `
                -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',"`"$ca`""
        } catch {
            Write-Err2 ("UAC 被拒绝或失败：" + $_.Exception.Message)
        }
    }

    Start-Sleep -Milliseconds 500
    if (Test-CaInstalled) {
        $left = Get-CaStores
        Write-Warn2 ("仍存在于: " + ($left -join ", "))
        Write-Info "可手动执行（管理员 PowerShell）："
        Write-Info '    certutil -delstore -user Root "MHWilds Beta Offline Root CA"'
        Write-Info '    certutil -delstore -machine Root "MHWilds Beta Offline Root CA"'
        Write-Info "或在 certmgr.msc（当前用户）/ certlm.msc（本机）里删除。"
    } else {
        Write-Ok "已移除（两个存储均已清理）"
    }
} else { Write-Info "本来就没装" }

# ---- 4. Steam 伪装 ----
Write-Info ""
Write-Info "[4/4] Steam 伪装层"
if ($All) {
    $game = Get-GameDir -Interactive
    if ($game) {
        $un = Join-Path $P.Steam "uninstall_emu.ps1"
        if (Test-Path $un) { & powershell -NoProfile -ExecutionPolicy Bypass -File $un -GameDir $game }
    }
} else {
    if (Test-Path (Join-Path $P.Steam "install_manifest.json")) {
        Write-Warn2 "检测到已安装的模拟层，如需一并移除请用 -All 重跑，或回菜单选 [5]"
    } else { Write-Info "未安装" }
}

Write-Head "完成"
Write-Info "hosts 原始备份仍在 _b\tools\hosts.bak_offline（如需完全还原可手动复制回去）"
Write-Info "日志与抓包留存在 _b\logs 和 _b\capture，可自行删除。"
