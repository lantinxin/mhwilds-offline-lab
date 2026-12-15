# hosts 相关公共函数 —— install_hosts.ps1 / hosts_guard.ps1 / status.ps1 共用
#
# 核心概念区分（**这是之前出过 bug 的地方**）：
#   * 监听地址（bind.conf）= 桩 bind() 的地址。可以是 0.0.0.0，表示监听所有本地地址。
#   * hosts 目标地址      = 域名要指向的那个 IP。**绝不能是 0.0.0.0**，
#                           hosts 里写 0.0.0.0 是无效条目，域名会解析失败。
#
# 早期版本把 bind.conf 的首字段直接当 hosts 的 IP 用。bind.conf 改成
# 0.0.0.0 之后，重跑 install_hosts.ps1 就会往 hosts 写 "0.0.0.0 <域名>"，
# 并且把原本正确的 127.0.0.1 条目当冲突注释掉，直接把可用状态搞坏。
# 所以这里必须显式换算，不能直接透传。

$script:MHW_MARKER    = "# === MHWilds offline stub begin ==="
$script:MHW_MARKER_END = "# === MHWilds offline stub end ==="

function Get-MhwHostsPath {
    return (Join-Path $env:SystemRoot "System32\drivers\etc\hosts")
}

# 读 bind.conf，返回 @{ Host = '0.0.0.0'; Port = 443 }
# bind.conf 位置由调用方传入 _b 根目录，避免各脚本各算一遍路径
function Get-MhwBindConf([string]$CoreDir) {
    $conf = Join-Path (Join-Path $CoreDir "stub") "bind.conf"
    $h = "0.0.0.0"
    $p = 443
    if (Test-Path $conf) {
        foreach ($line in (Get-Content $conf -Encoding UTF8)) {
            $t = $line.Trim()
            if (-not $t -or $t.StartsWith("#")) { continue }
            $parts = $t -split '\s+'
            if ($parts.Count -ge 1 -and $parts[0]) { $h = $parts[0] }
            if ($parts.Count -ge 2) {
                $n = 0
                if ([int]::TryParse($parts[1], [ref]$n) -and $n -gt 0 -and $n -lt 65536) { $p = $n }
            }
            break
        }
    }
    return @{ Host = $h; Port = $p }
}

# 把「监听地址」换算成「hosts 里该写的目标地址」。
#   0.0.0.0 / :: / *  → 127.0.0.1（通配监听，客户端走回环来连）
#   其它具体地址      → 原样返回（127.0.0.2 等）
function ConvertTo-MhwHostsTarget([string]$ListenAddr) {
    if (-not $ListenAddr) { return "127.0.0.1" }
    $a = $ListenAddr.Trim()
    if ($a -eq "0.0.0.0" -or $a -eq "::" -or $a -eq "*" -or $a -eq "[::]") {
        return "127.0.0.1"
    }
    return $a
}

# 一步到位：给 _b 根目录，拿到 hosts 该写的 IP
function Get-MhwHostsTargetIP([string]$CoreDir) {
    $b = Get-MhwBindConf $CoreDir
    return (ConvertTo-MhwHostsTarget $b.Host)
}

# 读 hosts_domains.txt，返回域名数组（已去注释/空行/去重）
function Get-MhwHostsDomains([string]$CoreDir) {
    $f = Join-Path (Join-Path $CoreDir "stub") "hosts_domains.txt"
    $out = New-Object System.Collections.Generic.List[string]
    $seen = @{}
    if (-not (Test-Path $f)) { return @() }
    foreach ($line in (Get-Content $f -Encoding UTF8)) {
        $t = $line.Trim()
        if (-not $t -or $t.StartsWith("#")) { continue }
        # 允许行尾注释
        $t = ($t -split '\s+')[0]
        if (-not $t -or $seen.ContainsKey($t.ToLower())) { continue }
        $seen[$t.ToLower()] = $true
        [void]$out.Add($t)
    }
    return $out.ToArray()
}
