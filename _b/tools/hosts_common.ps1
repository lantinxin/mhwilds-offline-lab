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

# ---- hosts 文件读写：必须显式 UTF-8 ----
#
# 为什么不能用 Get-Content / Set-Content 的默认编码（**这是 hosts 膨胀的根因**）：
#   Windows PowerShell 5.1 的 Get-Content 对**无 BOM** 文件按系统 ANSI（中文机器是 GBK）
#   解码。hosts 是无 BOM 的 UTF-8，只要里面有一行中文注释，读进来就是乱码，
#   再用 UTF8 写回，写进去的就是「乱码的 UTF-8 字节」，体积翻倍；下一轮再读再翻。
#
#   实测（临时文件，循环执行同一套读写逻辑）：
#     初始 720 B -> 1161 -> 1593 -> 2212 -> 3166 -> 4589 -> 6722 B
#   卸载同样会继续放大（一次 uninstall 从 6722 涨到 9745，再一次到 14535）。
#
#   UsbEAm / 加速器这类会重写 hosts 的程序会把这个过程放大几十倍：
#   本机 hosts.bak_langfix_20261217_001525 里出现过一条 232 KB 的单行，
#   hosts.bloated_20261224.bak 里达到 36 MB / 78 MB，整文件 325 MB。
#
# 所以：读写一律显式 UTF-8；写入 hosts 的标记行一律纯 ASCII。

# 读取 hosts 的所有行（UTF-8 无 BOM，保留空行）
function Read-MhwHostsLines([string]$Path) {
    return [System.IO.File]::ReadAllLines($Path, (New-Object System.Text.UTF8Encoding($false)))
}

# 写回 hosts（UTF-8 无 BOM）
function Write-MhwHostsLines([string]$Path, [string[]]$Lines) {
    [System.IO.File]::WriteAllLines($Path, $Lines, (New-Object System.Text.UTF8Encoding($false)))
}

# 本工具注释掉冲突条目时用的前缀。**必须是纯 ASCII。**
# 老版本这里写的是中文「# [MHWilds offline kit 已注释] 」，
# 那行会被 UsbEAm 反复转码叠写，是 hosts 从几百 KB 涨到几百 MB 的直接原因。
# 改回纯 ASCII 后，即使被别的工具重写也只会原样保留，不会再翻倍。
$script:MHW_DISABLED_PREFIX = "# [MHWilds-kit disabled] "

# 旧版前缀的 **ASCII 公共部分**，只用于识别历史遗留行。
#
# 刻意不写中文：脚本里只要出现中文字面量，BOM 一丢（编辑工具保存时很常见），
# 5.1 就按 GBK 解码 .ps1，字面量变成乱码，StartsWith 必然匹配失败 ——
# 实测过一次：BOM 丢失后那 4 条中文标记行完全没被迁移。
# 改用纯 ASCII 的公共前缀匹配，编码怎么变都不影响识别。
$script:MHW_LEGACY_ASCII_PREFIX = "# [MHWilds offline kit "

# 把老版本留下的中文标记行换成 ASCII 前缀（条目内容原样保留）。
# 旧格式形如  "# [MHWilds offline kit 已注释] 13.35.70.32 hjm.rebe.capcom.com #UHE_"
# 取 "] " 之后的部分重建，不需要知道中间那几个汉字是什么。
function ConvertFrom-MhwLegacyMarker([string]$Line) {
    if (-not $Line) { return $Line }
    if (-not $Line.StartsWith($script:MHW_LEGACY_ASCII_PREFIX)) { return $Line }
    $idx = $Line.IndexOf("] ")
    if ($idx -lt 0) { return $script:MHW_DISABLED_PREFIX.TrimEnd() }
    return ($script:MHW_DISABLED_PREFIX + $Line.Substring($idx + 2))
}

# 反向：去掉本工具加的前缀，得到原始条目（供卸载时还原）。
# 新旧两种前缀都认，同样只依赖 ASCII 字符。
function Get-MhwOriginalLine([string]$Line) {
    if (-not $Line) { return $Line }
    if ($Line.StartsWith($script:MHW_DISABLED_PREFIX)) {
        return $Line.Substring($script:MHW_DISABLED_PREFIX.Length)
    }
    if ($Line.StartsWith($script:MHW_LEGACY_ASCII_PREFIX)) {
        $idx = $Line.IndexOf("] ")
        if ($idx -lt 0) { return "" }
        return $Line.Substring($idx + 2)
    }
    return $Line
}

# 把连续空行压成一个。
#
# 为什么需要：每轮 install 都是「先删旧块、再在末尾加一个空行 + 新块」。
# 旧块前面那个分隔空行不会被块内删除带走，于是装一次净增一个空行。
# 块在末尾时还看不出问题，但 UsbEAm / 302 会把自己的内容追加到我们后面，
# 空行就被夹在中间、永远清不掉 —— 实测本机攒到 29 个连续空行（L78-106）。
# 所以不能只在末尾清，要全文件压缩。
function Compress-MhwBlankLines([string[]]$Lines) {
    $out = New-Object System.Collections.Generic.List[string]
    $prevBlank = $false
    foreach ($l in $Lines) {
        $isBlank = (-not $l) -or ($l.Trim() -eq "")
        if ($isBlank) {
            if ($prevBlank) { continue }
            $prevBlank = $true
            [void]$out.Add("")
        } else {
            $prevBlank = $false
            [void]$out.Add($l)
        }
    }
    return $out.ToArray()
}
