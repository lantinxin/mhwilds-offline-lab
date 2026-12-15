# 把 API 域名重定向到本地桩，并备份原始 hosts
# 必须以管理员身份运行
#
# ---- 关于「监听地址」和「hosts 目标地址」的区别（重要）----
#   bind.conf 里写的是桩的**监听地址**，可以是 0.0.0.0（监听全部本地地址）。
#   但 hosts 里写的必须是**具体 IP**，0.0.0.0 在 hosts 中不是合法目标，
#   写进去域名会解析失败。
#   所以这里统一用 Get-MhwHostsTargetIP 换算：0.0.0.0 -> 127.0.0.1。
#   早期版本直接把 bind.conf 首字段透传，bind.conf 改成 0.0.0.0 之后
#   会往 hosts 写 "0.0.0.0 <域名>" 并把正确的 127.0.0.1 条目当冲突注释掉。
#
# ---- 域名清单 ----
#   来自 _b\stub\hosts_domains.txt（唯一来源），不再在脚本里另写数组。
$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "hosts_common.ps1")

$CoreDir   = Split-Path $PSScriptRoot -Parent
$hostsPath = Get-MhwHostsPath
$marker    = $script:MHW_MARKER
$markerEnd = $script:MHW_MARKER_END
$backup    = Join-Path $PSScriptRoot "hosts.bak_offline"

# ---- 算出 hosts 该写的 IP 与要写的域名 ----
$bindInfo = Get-MhwBindConf $CoreDir
$stubIP   = ConvertTo-MhwHostsTarget $bindInfo.Host
$domains  = Get-MhwHostsDomains $CoreDir

if ($domains.Count -eq 0) {
    Write-Host ("找不到域名清单：_b\stub\hosts_domains.txt") -ForegroundColor Red
    exit 1
}

Write-Host ("监听地址 : " + $bindInfo.Host + ":" + $bindInfo.Port) -ForegroundColor DarkGray
if ($bindInfo.Host -ne $stubIP) {
    Write-Host ("  -> hosts 目标地址换算为 " + $stubIP + "（0.0.0.0 不能直接写进 hosts）") -ForegroundColor DarkGray
}
Write-Host ("域名清单 : " + $domains.Count + " 条（_b\stub\hosts_domains.txt）") -ForegroundColor DarkGray

$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$pr = New-Object Security.Principal.WindowsPrincipal($id)
if (-not $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "需要管理员权限。请以管理员身份重开 PowerShell 再执行。" -ForegroundColor Red
    exit 1
}

if (-not (Test-Path $backup)) {
    Copy-Item $hostsPath $backup -Force
    Write-Host ("已备份原始 hosts -> " + $backup)
}

$lines = @(Get-Content $hostsPath)

# ---- 先移除旧标记块 ----
if ($lines -match [regex]::Escape($marker)) {
    Write-Host "检测到已有标记块，先移除旧块再写入。" -ForegroundColor Yellow
    $out = @()
    $skip = $false
    foreach ($l in $lines) {
        if ($l -eq $marker) { $skip = $true; continue }
        if ($l -eq $markerEnd) { $skip = $false; continue }
        if (-not $skip) { $out += $l }
    }
    $lines = $out
}

# ---- 移除冲突条目 ----
# Windows 解析 hosts 时【靠前的条目优先】。加速器（UUU/迅游）会用 "#UHE_" 之类
# 的标记把同名域名指到公网 IP 并写在我们前面，导致我们的重定向失效。
# 这里把所有指向别处的同名条目注释掉（保留原行，前面加 #，便于人工还原）。
# 注意：指向 $stubIP 的条目不算冲突，会被上面的标记块清理掉。
$conflictPattern = '^\s*(?<ip>[0-9a-fA-F\.:]+)\s+(?<names>[^#\r\n]+)'
$cleaned = @()
$conflicts = @()
foreach ($l in $lines) {
    $m = [regex]::Match($l, $conflictPattern)
    if ($m.Success) {
        $ip = $m.Groups['ip'].Value
        $names = $m.Groups['names'].Value -split '\s+' | Where-Object { $_ }
        $hit = @($names | Where-Object { $domains -contains $_ })
        if ($hit.Count -gt 0 -and $ip -ne $stubIP) {
            $conflicts += $l
            $cleaned += ("# [MHWilds offline kit 已注释] " + $l)
            continue
        }
    }
    $cleaned += $l
}
$lines = $cleaned

if ($conflicts.Count -gt 0) {
    Write-Host ("已注释 " + $conflicts.Count + " 条指向别处的冲突条目（加速器常见）：") -ForegroundColor Yellow
    foreach ($c in $conflicts) { Write-Host ("    " + $c.Trim()) -ForegroundColor DarkYellow }
}

$block = @($marker, "# 由 _b/tools/install_hosts.ps1 生成，卸载用 uninstall_hosts.ps1")
foreach ($d in $domains) { $block += ($stubIP + "`t" + $d) }
$block += $markerEnd

$final = @($lines) + @("") + $block
[System.IO.File]::WriteAllLines($hostsPath, $final, (New-Object System.Text.UTF8Encoding($false)))

Write-Host ("hosts 已写入（重定向到 " + $stubIP + "）：") -ForegroundColor Green
foreach ($d in $domains) { Write-Host ("  " + $stubIP + "  " + $d) }

# hosts 改动后必须刷新 DNS，否则旧记录还在缓存里
ipconfig /flushdns 2>&1 | Out-Null

Write-Host "`n解析验证："
$bad = 0
foreach ($d in $domains) {
    $r = Resolve-DnsName $d -Type A -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress } | Select-Object -First 1
    $ip = if ($r) { $r.IPAddress } else { "" }
    if ($ip -eq $stubIP) {
        Write-Host ("  [OK] {0,-58} -> {1}" -f $d, $ip) -ForegroundColor Green
    } else {
        $bad++
        Write-Host ("  [!!] {0,-58} -> {1}" -f $d, $(if ($ip) { $ip } else { '解析失败' })) -ForegroundColor Red
    }
}
if ($bad -gt 0) {
    Write-Host ("`n有 " + $bad + " 个域名没有指向 " + $stubIP + "，检查是否有程序在重写 hosts。") -ForegroundColor Red
    Write-Host "可以用 hosts_guard.ps1 持续守护。" -ForegroundColor Yellow
} else {
    Write-Host "`n全部域名已指向本地桩。" -ForegroundColor Green
}
