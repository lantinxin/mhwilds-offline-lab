# 从根证书存储移除本地 CA
#
# 重要：本项目可能在**两个**存储里都装过 CA：
#   * CurrentUser\Root  —— install_ca.ps1 / 菜单 [1] 装的位置
#   * LocalMachine\Root —— 早期手动用 certutil 装过（第二阶段文档有记录）
#
# 旧版本只清理 CurrentUser，LocalMachine 里那份永远留着，
# 导致菜单 [7] 卸载后仍然提示「根证书 仍存在，请手动在 certmgr 里删除」。
# 这里两个存储都清，并且**逐个复查**，只有确实都消失了才报成功。
#
# 必须以管理员身份运行（写 LocalMachine\Root 需要）
$ErrorActionPreference = "Continue"

$CA_NAME_PATTERN = "*MHWilds Beta Offline*"

$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$pr = New-Object Security.Principal.WindowsPrincipal($id)
$isAdmin = $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    Write-Host "需要管理员权限（要清理 LocalMachine\Root）。" -ForegroundColor Red
    Write-Host "请以管理员身份重开 PowerShell 再执行，或从菜单 [7] 走 UAC 提权。" -ForegroundColor Yellow
    exit 1
}

function Get-OurCerts([string]$storeName, [string]$location) {
    try {
        return @(Get-ChildItem ("Cert:\" + $location + "\" + $storeName) -ErrorAction SilentlyContinue |
                 Where-Object { $_.Subject -like $CA_NAME_PATTERN })
    } catch {
        return @()
    }
}

# ---- 先盘点两个存储 ----
$targets = @(
    @{ Location = "CurrentUser";  Store = "Root"; Label = "CurrentUser\Root"  },
    @{ Location = "LocalMachine"; Store = "Root"; Label = "LocalMachine\Root" }
)

$totalFound = 0
foreach ($t in $targets) {
    $found = Get-OurCerts $t.Store $t.Location
    $totalFound += $found.Count
    if ($found.Count -gt 0) {
        Write-Host ("[" + $t.Label + "] 找到 " + $found.Count + " 张：") -ForegroundColor Yellow
        foreach ($c in $found) { Write-Host ("    " + $c.Thumbprint + "  " + $c.Subject) }
    } else {
        Write-Host ("[" + $t.Label + "] 无") -ForegroundColor DarkGray
    }
}

if ($totalFound -eq 0) {
    Write-Host "`n没有找到本 CA，无需卸载。" -ForegroundColor Green
    exit 0
}

# ---- 逐个移除 ----
# 用 certutil -delstore 而不是 X509Store.Remove：
#   1) Remove 在 CurrentUser\Root 上会抛 "Access is denied"，但证书其实已删掉
#      （PowerShell 的 Cert: 驱动器有缓存，删完立刻读仍能看到旧数据，导致误报失败）
#   2) certutil 是 Windows 自带工具，与 certmgr 行为一致，结果可预期
# 删除后统一用 certutil 复查，避免被 Cert: 的缓存骗到。
Write-Host ""
foreach ($t in $targets) {
    $found = Get-OurCerts $t.Store $t.Location
    if ($found.Count -eq 0) { continue }

    $scopeFlag = if ($t.Location -eq "CurrentUser") { "-user" } else { "" }

    foreach ($c in $found) {
        $thumb = $c.Thumbprint
        $out = & certutil $scopeFlag -delstore Root $thumb 2>&1
        if ($LASTEXITCODE -eq 0) {
            Write-Host ("[" + $t.Label + "] 已移除 " + $thumb) -ForegroundColor Green
        } else {
            Write-Host ("[" + $t.Label + "] certutil 返回 " + $LASTEXITCODE + " : " + ($out -join " ")) -ForegroundColor Yellow
        }
    }
}

# 让 Cert: 驱动器丢掉缓存（否则后面的复查会读到旧数据）
$env:Path = $env:Path
try { [System.Security.Cryptography.X509Certificates.X509Store] | Out-Null } catch {}

# ---- 复查：两个存储都必须干净 ----
Write-Host ""
$leftover = @()
foreach ($t in $targets) {
    $scopeFlag = if ($t.Location -eq "CurrentUser") { "-user" } else { "" }
    # 用 certutil 而不是 Cert: 驱动器复查 —— 后者有缓存，删完立刻读仍会看到旧数据
    $hit = & certutil $scopeFlag -store Root 2>&1 | Select-String "MHWilds Beta Offline"
    if ($hit) {
        foreach ($h in $hit) { $leftover += ($t.Label + "  " + ($h.Line -replace '\s+', ' ').Trim()) }
    }
}

if ($leftover.Count -eq 0) {
    Write-Host "完成：两个证书存储均已清理干净（certutil 复查确认）。" -ForegroundColor Green
    exit 0
}

Write-Host ("仍有 " + $leftover.Count + " 处未移除：") -ForegroundColor Red
$leftover | ForEach-Object { Write-Host ("    " + $_) -ForegroundColor Red }
Write-Host ""
Write-Host "可手动删除（管理员 PowerShell）：" -ForegroundColor Yellow
foreach ($t in $targets) {
    Write-Host ('    certutil -delstore -' + $(if ($t.Location -eq "CurrentUser") { "user" } else { "machine" }) + ' Root "MHWilds Beta Offline Root CA"')
}
Write-Host ""
Write-Host "或在 certmgr.msc / certlm.msc 里手动删除。" -ForegroundColor Yellow
exit 1
