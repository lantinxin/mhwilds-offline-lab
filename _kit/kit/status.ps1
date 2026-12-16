param([switch]$Quick)

. (Join-Path $PSScriptRoot "common.ps1")
$P = Get-KitPaths

# hosts 目标 IP / 域名清单的共享逻辑（_b\tools\hosts_common.ps1）
$hostsCommon = Join-Path $P.Tools "hosts_common.ps1"
if (Test-Path $hostsCommon) { . $hostsCommon }

$stub  = if (Test-StubRunning) { "运行中 (PID " + (Get-StubPid) + ")" } else { "未运行" }
$hosts = if (Test-HostsConfigured) { "已配置" } else { "未配置" }
$ca    = if (Test-CaInstalled) { "已安装" } else { "未安装" }
$gdir  = Get-GameDir

# CA 一致性：磁盘 CA 与信任库 CA 必须是同一张。
# 只看「装了没装」不够 —— 本工具在不同目录各有一套 CA，
# 信任库残留别处的旧 CA 时同样会 R1152，而 Test-CaInstalled 依然报「已安装」。
$caCheck = Get-CaConsistency
$caState = switch ($caCheck.Status) {
    'ok'       { "一致" }
    'missing'  { "未安装（磁盘 CA 不在信任库）" }
    'mismatch' { "不一致（信任库是别的 CA）" }
    'nocert'   { "缺证书文件" }
    default    { "未知" }
}

# 供 Start.cmd 解析的三行
Write-Output ("STUB="  + $stub)
Write-Output ("HOSTS=" + $hosts)
Write-Output ("CA="    + $ca)

if ($Quick) { return }

$game = Get-GameDir -Interactive
Write-Head "详细状态"

Write-Info ("核心目录   : " + $P.Core)
Write-Info ("游戏目录   : " + $(if ($game) { $game } else { "未找到（可在 start.ps1 里用 -GameDir 指定）" }))
Write-Info ("桩         : " + $stub)
Write-Info ("hosts      : " + $hosts)
Write-Info ("根证书     : " + $ca)
Write-Info ("CA 一致性  : " + $caState)

# 不一致时给出可操作的具体信息，不要只说「不一致」
if ($caCheck.Status -eq 'ok') {
    Write-Info ("             指纹 " + $caCheck.Disk)
} elseif ($caCheck.Status -eq 'mismatch') {
    Write-Warn2 "磁盘 CA 与信任库不是同一张，客户端会因 TLS 校验失败报 R1152。"
    Write-Info  ("             磁盘 CA   : " + $caCheck.Disk)
    foreach ($tp in $caCheck.Trusted) { Write-Info ("             信任库 CA : " + $tp) }
    Write-Info  "             修复：重跑菜单 [1] 一键安装（会重装当前目录的 CA）"
} elseif ($caCheck.Status -eq 'missing') {
    Write-Warn2 "磁盘 CA 未安装到信任库，客户端会因 TLS 校验失败报 R1152。"
    Write-Info  ("             磁盘 CA   : " + $caCheck.Disk)
    Write-Info  "             修复：重跑菜单 [1] 一键安装"
} elseif ($caCheck.Status -eq 'nocert') {
    Write-Warn2 "找不到 _b\certs\ca\rootCA.crt，请先跑菜单 [1] 生成证书。"
}

if (Test-GameRunning) { Write-Info "游戏进程   : 运行中" } else { Write-Info "游戏进程   : 未运行" }

if (Test-Path $P.Steam) {
    $payload = Join-Path $P.Steam "payload\steam_api64.dll"
    $manifest = Join-Path $P.Steam "install_manifest.json"
    if (Test-Path $manifest) { Write-Warn2 "Steam 伪装   : 已安装" }
    elseif (Test-Path $payload) { Write-Info "Steam 伪装   : 未安装（载荷已就绪）" }
    else { Write-Info "Steam 伪装   : 未安装（载荷缺失，需自行下载 Goldberg）" }
}

Write-Head "hosts 里的重定向条目"
# 不再硬编码 127.0.0.1：bind.conf 的监听地址可能是 0.0.0.0，
# 而 hosts 里实际写的是换算后的具体 IP（见 hosts_common.ps1）。
# 只列本工具清单内的域名 —— 否则会把 steamcommunity_302 那上百条一起打出来。
$h = Join-Path $env:SystemRoot "System32\drivers\etc\hosts"
if (Test-Path $h) {
    $targetIP = Get-MhwHostsTargetIP $P.Core
    $domains  = Get-MhwHostsDomains $P.Core
    $all = [System.IO.File]::ReadAllLines($h)

    $ours = @()
    $stray = @()
    foreach ($l in $all) {
        $m = [regex]::Match($l, '^\s*(?<ip>[0-9a-fA-F\.:]+)\s+(?<name>\S+)')
        if (-not $m.Success) { continue }
        $ip   = $m.Groups['ip'].Value
        $name = $m.Groups['name'].Value
        if ($domains -notcontains $name) { continue }
        if ($ip -eq $targetIP) { $ours += $l.Trim() } else { $stray += $l.Trim() }
    }

    Write-Info ("目标 IP " + $targetIP + "，本工具域名 " + $domains.Count + " 条中命中 " + $ours.Count + " 条")
    $ours | ForEach-Object { Write-Host ("    " + $_) -ForegroundColor DarkGray }

    $missing = @($domains | Where-Object { $d = $_; -not ($ours | Where-Object { $_ -match ("\s" + [regex]::Escape($d) + "\s*$") }) })
    if ($missing.Count -gt 0) {
        Write-Warn2 ("有 " + $missing.Count + " 个域名没有指向 " + $targetIP + "：")
        $missing | ForEach-Object { Write-Host ("    " + $_) -ForegroundColor DarkYellow }
        Write-Info "  回菜单选 [1] 一键安装可修复。"
    }
    if ($stray.Count -gt 0) {
        Write-Warn2 ("有 " + $stray.Count + " 条同名域名指向别处（会被靠前的条目抢先生效）：")
        $stray | Select-Object -First 8 | ForEach-Object { Write-Host ("    " + $_) -ForegroundColor DarkYellow }
    }
}

Write-Head ("监听端口 " + (Get-StubAddress))
$c = Get-NetTCPConnection -LocalPort $STUB_PORT -State Listen -ErrorAction SilentlyContinue
if ($c) { $c | ForEach-Object { Write-Info ("监听 " + $_.LocalAddress + ":" + $_.LocalPort + "  PID " + $_.OwningProcess) } }
else { Write-Info "未监听" }

$other = Get-Loopback443Owner
if ($other -and -not (Test-StubProcess ((Get-NetTCPConnection -LocalPort 443 -State Listen -ErrorAction SilentlyContinue |
        Where-Object { $_.LocalAddress -eq "127.0.0.1" } | Select-Object -First 1).OwningProcess))) {
    Write-Info ("提示：127.0.0.1:443 由 " + $other + " 占用（与本工具无关，不影响桩）")
}

Write-Head "最近日志"
$log = Get-ChildItem (Join-Path $P.Logs "stub_*.log") -ErrorAction SilentlyContinue |
       Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($log) {
    Write-Info ($log.Name + "   " + [math]::Round($log.Length/1KB,1) + " KB   " + $log.LastWriteTime)
    Get-Content $log.FullName | Where-Object { $_ -notmatch 'STATS' } | Select-Object -Last 8 |
        ForEach-Object { Write-Host ("    " + $_) -ForegroundColor DarkGray }
} else { Write-Info "（无）" }
