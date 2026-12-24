# hosts 守护：每 N 秒检查标记块，被其他程序（迅游/加速器/Steam）删掉就立刻恢复
# 必须以管理员身份运行（写 hosts 需要）
#
# 用法：
#   powershell -ExecutionPolicy Bypass -File _b\tools\hosts_guard.ps1
#   powershell -ExecutionPolicy Bypass -File _b\tools\hosts_guard.ps1 -Interval 2
#   Ctrl-C 停止
#
# 域名清单与目标 IP 都来自共享逻辑（hosts_domains.txt / bind.conf），
# 不再在本脚本里硬编码，避免与 install_hosts.ps1 走样。
# 早期版本硬编码 127.0.0.1 且少了 S3 桶域名，一旦启用守护会把
# 0.0.0.0 方案打回原形、并丢掉存档上传所需的 S3 重定向。

param([int]$Interval = 3)

$ErrorActionPreference = "Continue"

. (Join-Path $PSScriptRoot "hosts_common.ps1")

$CoreDir   = Split-Path $PSScriptRoot -Parent
$hosts     = Get-MhwHostsPath
$marker    = $script:MHW_MARKER
$markerEnd = $script:MHW_MARKER_END

$stubIP  = Get-MhwHostsTargetIP $CoreDir
$domains = Get-MhwHostsDomains $CoreDir

if ($domains.Count -eq 0) {
    Write-Host "找不到域名清单：_b\stub\hosts_domains.txt" -ForegroundColor Red
    exit 1
}

$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$pr = New-Object Security.Principal.WindowsPrincipal($id)
if (-not $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "需要管理员权限（写 hosts）。请右键以管理员身份运行 PowerShell 后再执行。" -ForegroundColor Red
    exit 1
}

function Restore-Block {
    # 显式 UTF-8 读取：5.1 的 Get-Content 默认按 ANSI(GBK) 解码无 BOM 的 hosts，
    # 中文行会变乱码再被写回，每轮体积翻倍（详见 hosts_common.ps1 顶部说明）。
    $lines = @(Read-MhwHostsLines $hosts)
    $out = @()
    $skip = $false
    foreach ($l in $lines) {
        if ($l -eq $marker) { $skip = $true; continue }
        if ($l -eq $markerEnd) { $skip = $false; continue }
        if (-not $skip) { $out += $l }
    }
    # 清掉历史遗留的连续空行（旧块前的分隔空行会越攒越多，实测到 29 个）
    $out = Compress-MhwBlankLines $out
    # 说明行必须是纯 ASCII：中文行会被 UsbEAm / 加速器反复转码叠写
    $block = @($marker, "# Maintained by hosts_guard.ps1")
    foreach ($d in $domains) { $block += ($stubIP + "`t" + $d) }
    $block += $markerEnd
    $final = @($out) + @("") + $block
    Write-MhwHostsLines $hosts $final
    ipconfig /flushdns | Out-Null
}

# 标记块存在还不够：块里每条域名都必须指向 $stubIP，否则同样要修。
# （加速器会把同名条目插到块前面，块本身没被动，但解析已经错了）
function Test-BlockHealthy {
    $lines = Get-Content $hosts -Raw -ErrorAction SilentlyContinue
    if ($null -eq $lines -or $lines -notmatch [regex]::Escape($marker)) { return $false }

    $text = [System.IO.File]::ReadAllLines($hosts)
    $inBlock = $false
    $seen = @{}
    foreach ($l in $text) {
        if ($l -eq $marker) { $inBlock = $true; continue }
        if ($l -eq $markerEnd) { $inBlock = $false; continue }
        if (-not $inBlock) { continue }
        $t = $l.Trim()
        if (-not $t -or $t.StartsWith("#")) { continue }
        $p = $t -split '\s+'
        if ($p.Count -ge 2 -and $p[0] -eq $stubIP) { $seen[$p[1].ToLower()] = $true }
    }
    foreach ($d in $domains) {
        if (-not $seen.ContainsKey($d.ToLower())) { return $false }
    }
    return $true
}

Write-Host ("hosts 守护已启动，间隔 " + $Interval + " 秒，Ctrl-C 停止") -ForegroundColor Cyan
Write-Host ("  目标 IP : " + $stubIP) -ForegroundColor DarkGray
Write-Host ("  域名数  : " + $domains.Count) -ForegroundColor DarkGray
$fixed = 0
while ($true) {
    try {
        if (-not (Test-BlockHealthy)) {
            Restore-Block
            $fixed++
            $ts = Get-Date -Format "HH:mm:ss"
            Write-Host ("[" + $ts + "] hosts 被重置或不完整 -> 已恢复（第 " + $fixed + " 次）") -ForegroundColor Yellow
        }
    } catch {
        Write-Host ("检查失败: " + $_.Exception.Message) -ForegroundColor Red
    }
    Start-Sleep -Seconds $Interval
}
