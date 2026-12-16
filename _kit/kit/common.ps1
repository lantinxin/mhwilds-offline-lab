# 公共函数：被 kit\*.ps1 点 source 引用
# 约定：$CORE 由各脚本自己算出来 = <根>\_b

$ErrorActionPreference = "Stop"

function Get-KitPaths {
    $kitDir  = Split-Path $PSScriptRoot -Parent          # _kit
    $root    = Split-Path $kitDir -Parent                # 项目根
    return @{
        Kit    = $kitDir
        Root   = $root
        Core   = Join-Path $root "_b"
        Stub   = Join-Path $root "_b\stub"
        Tools  = Join-Path $root "_b\tools"
        Certs  = Join-Path $root "_b\certs"
        Logs   = Join-Path $root "_b\logs"
        Steam  = Join-Path $root "_b\steam_emu"
    }
}

# 读取桩的绑定地址：_b\stub\bind.conf 里一行 "IP PORT"
# 默认 127.0.0.1 443；需要避开 127.0.0.1:443 占用时改成 127.0.0.2 443。
# hosts 里写的 IP 必须与这里一致，所以 install_hosts.ps1 也读同一个文件。
function Get-StubBind {
    $conf = Join-Path (Get-KitPaths).Stub "bind.conf"
    $hostAddr = "127.0.0.1"
    $portAddr = 443
    if (Test-Path $conf) {
        foreach ($line in (Get-Content $conf -Encoding UTF8)) {
            $t = $line.Trim()
            if (-not $t) { continue }
            if ($t.StartsWith("#")) { continue }
            $parts = $t -split '\s+'
            if ($parts.Count -ge 1) { $hostAddr = $parts[0] }
            if ($parts.Count -ge 2) {
                $n = 0
                if ([int]::TryParse($parts[1], [ref]$n) -and $n -gt 0 -and $n -lt 65536) { $portAddr = $n }
            }
            break
        }
    }
    return @{ Host = $hostAddr; Port = $portAddr }
}

function Test-GameRoot([string]$dir) {
    if (-not $dir) { return $false }
    try {
        $probe = Join-Path $dir "MonsterHunterWilds.exe"
        return (Test-Path -LiteralPath $probe -ErrorAction SilentlyContinue)
    } catch {
        return $false      # 盘符不存在 / 路径非法
    }
}

function Resolve-GameCandidate([string]$pathInput) {
    # 把用户输入/拖入的路径解析成游戏根目录；失败返回 $null。
    if (-not $pathInput) { return $null }
    $p = $pathInput.Trim()
    $p = $p.Trim('"').Trim("'").Trim()
    # 去掉拖拽时附带的尾部空白与换行
    $p = $p -replace "[\r\n]+$", ""
    if (-not $p) { return $null }

    if (Test-GameRoot $p) { return $p }

    # 常见上级目录 -> 自动补全
    $suffixes = @(
        "MonsterHunterWildsBetatest",
        "steamapps\common\MonsterHunterWildsBetatest",
        "common\MonsterHunterWildsBetatest"
    )
    foreach ($s in $suffixes) {
        try { $cand = Join-Path $p $s } catch { continue }
        if (Test-GameRoot $cand) { return $cand }
    }

    # 用户可能拖了 exe 本身
    if ($p -like "*MonsterHunterWilds.exe") {
        $dir = Split-Path $p -Parent
        if (Test-GameRoot $dir) { return $dir }
    }
    return $null
}

function Get-GameDir {
    param(
        [string]$Override,
        [switch]$Interactive
    )

    # 1) 显式指定
    if ($Override) {
        $r = Resolve-GameCandidate $Override
        if ($r) { return $r }
        Write-Warn2 ("指定的路径里没有 MonsterHunterWilds.exe: " + $Override)
    }

    # 2) 已知默认位置
    $guess = "E:\SteamLibrary\steamapps\common\MonsterHunterWildsBetatest"
    if (Test-GameRoot $guess) { return $guess }

    # 3) 从 Steam 库配置里找
    $vdfs = @(
        "C:\Program Files (x86)\Steam\steamapps\libraryfolders.vdf",
        "C:\Program Files\Steam\steamapps\libraryfolders.vdf"
    )
    foreach ($vdf in $vdfs) {
        if (-not (Test-Path $vdf)) { continue }
        $txt = Get-Content $vdf -Raw
        foreach ($m in [regex]::Matches($txt, '"path"\s+"([^"]+)"')) {
            $lib = $m.Groups[1].Value -replace '\\\\', '\'
            $cand = Join-Path $lib "steamapps\common\MonsterHunterWildsBetatest"
            if (Test-GameRoot $cand) { return $cand }
        }
    }

    # 4) 常见盘符快速扫（只扫一层，避免卡）
    foreach ($drive in (Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Used -ne $null })) {
        foreach ($rel in @(
            "SteamLibrary\steamapps\common\MonsterHunterWildsBetatest",
            "Steam\steamapps\common\MonsterHunterWildsBetatest",
            "Program Files (x86)\Steam\steamapps\common\MonsterHunterWildsBetatest"
        )) {
            $cand = Join-Path ($drive.Name + ":\") $rel
            if (Test-GameRoot $cand) { return $cand }
        }
    }

    if (-not $Interactive) { return $null }

    # 5) 手动输入 / 拖入
    Write-Warn2 "自动查找失败，需要手动指定游戏目录。"
    Write-Info  "  可以接受这几种输入："
    Write-Info  "    - 游戏根目录（含 MonsterHunterWilds.exe）"
    Write-Info  "    - Steam 库根目录（含 steamapps）"
    Write-Info  "    - steamapps 目录、common 目录"
    Write-Info  "    - 直接把文件夹拖进这个窗口"
    Write-Info  ""

    for ($i = 0; $i -lt 5; $i++) {
        $raw = Read-Host "  游戏目录（直接回车跳过）"
        if (-not $raw) { return $null }
        $r = Resolve-GameCandidate $raw
        if ($r) {
            Write-Ok ("已定位: " + $r)
            return $r
        }
        Write-Err2 "这个路径下找不到 MonsterHunterWilds.exe，再试一次。"
    }
    Write-Err2 "多次未成功，已放弃。"
    return $null
}

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $pr = New-Object Security.Principal.WindowsPrincipal($id)
    return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# 桩的监听地址来自 _b\stub\bind.conf（默认 127.0.0.1 443）
$script:STUB_BIND = Get-StubBind
$script:STUB_HOST = $script:STUB_BIND.Host
$script:STUB_PORT = $script:STUB_BIND.Port

function Get-StubAddress {
    return ($script:STUB_HOST + ":" + $script:STUB_PORT)
}

# 判断某个 PID 是不是我们的桩：看命令行里有没有 stub_server.py
# 只按端口判定会误伤占用 443 的其它程序（例如 steamcommunity_302、其它本地代理）
function Test-StubProcess([int]$processId) {
    if (-not $processId) { return $false }
    try {
        $p = Get-CimInstance Win32_Process -Filter ("ProcessId=" + $processId) -ErrorAction Stop
    } catch {
        return $false
    }
    if (-not $p -or -not $p.CommandLine) { return $false }
    return ($p.CommandLine -match 'stub_server\.py')
}

function Get-StubPid {
    # 1) 先按命令行精确找桩（最可靠，不依赖端口）
    $procs = Get-CimInstance Win32_Process -Filter "Name='python.exe'" -ErrorAction SilentlyContinue |
             Where-Object { $_.CommandLine -and $_.CommandLine -match 'stub_server\.py' }
    if ($procs) { return ($procs | Select-Object -First 1).ProcessId }

    # 2) 兜底：我们自己的监听地址上有连接，且确实是 python 起的桩
    $c = Get-NetTCPConnection -LocalPort $script:STUB_PORT -State Listen -ErrorAction SilentlyContinue |
         Where-Object { $_.LocalAddress -eq $script:STUB_HOST } | Select-Object -First 1
    if ($c -and (Test-StubProcess $c.OwningProcess)) { return $c.OwningProcess }
    return $null
}

function Test-StubRunning {
    return [bool](Get-StubPid)
}

# 我们的监听地址被非桩程序占用时给出明确提示
function Get-StubPortOwner {
    $c = Get-NetTCPConnection -LocalPort $script:STUB_PORT -State Listen -ErrorAction SilentlyContinue |
         Where-Object { $_.LocalAddress -eq $script:STUB_HOST } | Select-Object -First 1
    if (-not $c) { return $null }
    $name = "PID " + $c.OwningProcess
    try {
        $p = Get-Process -Id $c.OwningProcess -ErrorAction Stop
        $name = $p.ProcessName + " (PID " + $c.OwningProcess + ")"
    } catch { }
    return $name
}

# 443 上的其它占用者（当桩不在 127.0.0.1 时用于诊断提示）
function Get-Loopback443Owner {
    $c = Get-NetTCPConnection -LocalPort 443 -State Listen -ErrorAction SilentlyContinue |
         Where-Object { $_.LocalAddress -eq "127.0.0.1" } | Select-Object -First 1
    if (-not $c) { return $null }
    try {
        $p = Get-Process -Id $c.OwningProcess -ErrorAction Stop
        return ($p.ProcessName + " (PID " + $c.OwningProcess + ")")
    } catch { }
    return ("PID " + $c.OwningProcess)
}

function Test-HostsConfigured {
    $h = Join-Path $env:SystemRoot "System32\drivers\etc\hosts"
    if (-not (Test-Path $h)) { return $false }
    $t = [System.IO.File]::ReadAllText($h)
    return ($t -match [regex]::Escape("# === MHWilds offline stub begin ==="))
}

function Test-CaInstalled {
    # 两个存储都要查：install_ca.ps1 装 CurrentUser，早期也可能手动装过 LocalMachine。
    # 只查 CurrentUser 会导致「明明还装着却报未安装」，或卸载后误判残留。
    foreach ($loc in @("CurrentUser", "LocalMachine")) {
        $c = Get-ChildItem ("Cert:\" + $loc + "\Root") -ErrorAction SilentlyContinue |
             Where-Object { $_.Subject -like "*MHWilds Beta Offline*" }
        if ($c) { return $true }
    }
    return $false
}

# 返回本 CA 在哪些存储里存在，用于状态显示与卸载前盘点
function Get-CaStores {
    $out = @()
    foreach ($loc in @("CurrentUser", "LocalMachine")) {
        $c = Get-ChildItem ("Cert:\" + $loc + "\Root") -ErrorAction SilentlyContinue |
             Where-Object { $_.Subject -like "*MHWilds Beta Offline*" }
        if ($c) { $out += $loc }
    }
    return $out
}

# 读取磁盘上的根 CA 证书（_b\certs\ca\rootCA.crt）
# 返回 X509Certificate2 或 $null
function Get-DiskCa {
    $p = Join-Path (Get-KitPaths).Certs "ca\rootCA.crt"
    if (-not (Test-Path $p)) { return $null }
    try {
        return New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($p)
    } catch {
        return $null
    }
}

# 列出信任库中所有「本工具签发的」根 CA 指纹（可能有多张，来自不同目录的旧安装）
# 返回 @{ Store=..; Thumbprint=..; NotAfter=.. } 数组
function Get-TrustedCaList {
    $out = @()
    foreach ($loc in @("CurrentUser", "LocalMachine")) {
        $list = Get-ChildItem ("Cert:\" + $loc + "\Root") -ErrorAction SilentlyContinue |
                Where-Object { $_.Subject -like "*MHWilds Beta Offline*" }
        foreach ($c in $list) {
            $out += [PSCustomObject]@{
                Store      = $loc
                Thumbprint = $c.Thumbprint
                NotAfter   = $c.NotAfter
            }
        }
    }
    return $out
}

# CA 一致性检查：磁盘 CA 与信任库 CA 必须是同一张，否则客户端 TLS 校验失败 -> R1152
#
# 背景：本工具在不同目录各自生成一套 CA（工作区、test\、历史测试\ …）。
# 桩用「当前目录」的 CA 签叶子证书，但信任库可能残留别处的旧 CA，
# 或当前目录的 CA 从未装过。两种情况下都会出现「握手成功但不发请求」的
# R1152，现象与证书 SAN 缺失完全一样，极难辨认。
#
# 返回 @{
#   Status = 'ok' | 'missing' | 'mismatch' | 'nocert'
#   Disk   = 磁盘 CA 指纹（无则为 $null）
#   Trusted= 信任库中的 CA 指纹数组
# }
function Get-CaConsistency {
    $disk = Get-DiskCa
    if (-not $disk) {
        return @{ Status = 'nocert'; Disk = $null; Trusted = @() }
    }

    $trusted = Get-TrustedCaList
    $diskTp  = $disk.Thumbprint
    $tps     = @($trusted | ForEach-Object { $_.Thumbprint } | Select-Object -Unique)

    if ($tps.Count -eq 0) {
        return @{ Status = 'missing'; Disk = $diskTp; Trusted = @() }
    }
    if ($tps.Count -eq 1 -and $tps[0] -eq $diskTp) {
        return @{ Status = 'ok'; Disk = $diskTp; Trusted = $tps }
    }
    return @{ Status = 'mismatch'; Disk = $diskTp; Trusted = $tps }
}

function Test-GameRunning {
    return [bool](Get-Process MonsterHunterWilds -ErrorAction SilentlyContinue)
}

# ---- 原生程序调用（避开 Windows PowerShell 5.1 的 NativeCommandError 陷阱）----
#
# 背景（真实踩坑，2026-12-16 其他用户反馈）：
#   common.ps1 顶部有 $ErrorActionPreference = "Stop"。在 PowerShell 5.1 下，
#   只要原生程序往 stderr 写了**任何**内容，5.1 就会把它包装成 ErrorRecord 并
#   当作终止错误抛出，报错形如：
#       + CategoryInfo : NotSpecified: (Traceback ...:String) [], RemoteException
#       + FullyQualifiedErrorId : NativeCommandError
#   连 `2>$null` / `2>&1 | Out-Null` 都拦不住 —— 因为错误在重定向生效前就产生了。
#
#   致命之处在于**它只在失败路径上触发**：依赖齐全时 python 不写 stderr，一切正常；
#   一旦缺依赖，python 打印 Traceback 到 stderr，脚本当场崩在依赖检查那一行，
#   用户看到的就是一屏红色 Traceback，根本走不到「正在安装依赖」那一步。
#   所以开发机上永远测不出来，换台新机器必崩。
#
#   修法：调用期间把 $ErrorActionPreference 临时降为 Continue，并用 2>&1 把
#   stderr 合并进管道转成字符串。这样既拿到输出，又不会抛错。
#
# 返回 @{ Output = <string[]>; ExitCode = <int> }
#
# $Env 参数用于临时注入环境变量（键=值），调用结束后自动还原。
# 典型用途：跑 Python 脚本时传 PYTHONIOENCODING=utf-8。
# 不传的话，Python 在中文 Windows 上会按控制台代码页(GBK)编码输出，
# 而中文 Windows 控制台又按 GBK 解码 —— 一旦脚本里的中文是 UTF-8 字面量，
# 回显就是一片乱码。设成 utf-8 后 Python 输出的 UTF-8 字节能被控制台正确显示。
function Invoke-Native {
    param(
        [Parameter(Mandatory=$true)][string]$Exe,
        [string[]]$Arguments = @(),
        [hashtable]$Env = @{}
    )

    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'

    # 记录并设置临时环境变量，结束时原样还原
    $savedEnv = @{}
    foreach ($k in $Env.Keys) {
        $savedEnv[$k] = [Environment]::GetEnvironmentVariable($k, 'Process')
        [Environment]::SetEnvironmentVariable($k, [string]$Env[$k], 'Process')
    }

    $lines = @()
    $code = 0
    try {
        # 2>&1 必须在 Continue 之下才安全；"$_" 把 ErrorRecord 转成纯字符串
        $lines = @(& $Exe @Arguments 2>&1 | ForEach-Object { [string]$_ })
        $code = $LASTEXITCODE
        if ($null -eq $code) { $code = 0 }
    } catch {
        # 连进程都起不来（找不到 exe、权限不足等）才会到这里
        $lines = @([string]$_.Exception.Message)
        $code = -1
    } finally {
        $ErrorActionPreference = $prevEap
        foreach ($k in $savedEnv.Keys) {
            [Environment]::SetEnvironmentVariable($k, $savedEnv[$k], 'Process')
        }
    }

    return @{ Output = $lines; ExitCode = $code }
}

# 调用 Python 的统一入口：固定带上 UTF-8 输出编码，避免中文回显乱码
function Invoke-Python {
    param(
        [string[]]$Arguments = @()
    )
    return Invoke-Native -Exe "python" -Arguments $Arguments `
                         -Env @{ "PYTHONIOENCODING" = "utf-8"; "PYTHONUTF8" = "1" }
}

# 静默执行，只要退出码是否 == 0
function Test-NativeOk {
    param(
        [Parameter(Mandatory=$true)][string]$Exe,
        [string[]]$Arguments = @()
    )
    $r = Invoke-Native -Exe $Exe -Arguments $Arguments
    return ($r.ExitCode -eq 0)
}

function Write-Head([string]$text) {
    Write-Host ""
    Write-Host ("=== " + $text + " ===") -ForegroundColor Cyan
}

function Write-Ok([string]$text)   { Write-Host ("  [OK]   " + $text) -ForegroundColor Green }
function Write-Warn2([string]$text){ Write-Host ("  [注意] " + $text) -ForegroundColor Yellow }
function Write-Err2([string]$text) { Write-Host ("  [失败] " + $text) -ForegroundColor Red }
function Write-Info([string]$text) { Write-Host ("  " + $text) }
