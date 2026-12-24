# 移除 install_hosts.ps1 写入的重定向块
# 必须以管理员身份运行
$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "hosts_common.ps1")

$hostsPath = Get-MhwHostsPath
$marker    = $script:MHW_MARKER
$markerEnd = $script:MHW_MARKER_END
$backup    = Join-Path $PSScriptRoot "hosts.bak_offline"

$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$pr = New-Object Security.Principal.WindowsPrincipal($id)
if (-not $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "需要管理员权限。请以管理员身份重开 PowerShell 再执行。" -ForegroundColor Red
    exit 1
}

# 显式 UTF-8 读取：不能用 Get-Content 的默认编码。
# 5.1 下默认按 ANSI(GBK) 解码无 BOM 的 hosts，中文行会先变乱码再被写回，
# 每过一轮体积翻倍（详见 hosts_common.ps1 顶部说明）。
$lines     = @(Read-MhwHostsLines $hostsPath)
$hadBlock  = [bool]($lines -match [regex]::Escape($marker))

$out = @()
$skip = $false
foreach ($l in $lines) {
    if ($l -eq $marker) { $skip = $true; continue }
    if ($l -eq $markerEnd) { $skip = $false; continue }
    if (-not $skip) { $out += $l }
}

# 清掉历史遗留的连续空行（旧块前的分隔空行会越攒越多，实测到 29 个）
$out = Compress-MhwBlankLines $out

# 把本工具注释掉的冲突条目原样还原：去掉我们加的前缀就是原行。
# 不还原的话，卸载后加速器（302 / UUU / 迅游）写的同名条目仍是注释状态，
# 表现为「已卸载但加速器不生效」。
$restored = 0
for ($i = 0; $i -lt $out.Count; $i++) {
    $l = $out[$i]
    if (-not $l) { continue }
    # 新旧两种前缀都由 hosts_common.ps1 里的纯 ASCII 逻辑识别，这里不写中文
    $orig = Get-MhwOriginalLine $l
    if ($orig -ne $l) {
        $out[$i] = $orig
        $restored++
    }
}

Write-MhwHostsLines $hostsPath $out

if ($hadBlock) {
    Write-Host "已移除重定向块。" -ForegroundColor Green
} else {
    Write-Host "没有找到标记块，hosts 未被本工具修改过。" -ForegroundColor Yellow
}
if ($restored -gt 0) {
    Write-Host ("已还原 " + $restored + " 条被本工具注释掉的条目。") -ForegroundColor Green
}

if (Test-Path $backup) {
    Write-Host ("原始 hosts 备份仍在：" + $backup)
    Write-Host "如需完全还原：Copy-Item `"$backup`" `"$hostsPath`" -Force"
}

Write-Host "`n刷新 DNS 缓存 ..."
ipconfig /flushdns | Out-Null
Write-Host "完成。"
