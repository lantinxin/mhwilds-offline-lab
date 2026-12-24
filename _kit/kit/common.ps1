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
    $procs = Get-CimInstance Win32_Process -Filter "Name='python.exe' OR Name='python3.exe'" -ErrorAction SilentlyContinue |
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

# ---- Python 解释器定位（避开 Microsoft Store 的 0 字节占位符）----
#
# 背景（2026-12-18 其他用户反馈）：
#   Windows 10/11 默认在用户 PATH 里放了一个 0 字节的
#   %LOCALAPPDATA%\Microsoft\WindowsApps\python.exe（应用执行别名 / App Execution Alias）。
#   只要装 Python 时没勾 "Add to PATH"（或真实 Python 排在它后面），
#   Get-Command python 就会找到这个占位符：它执行后立刻返回退出码 9009、
#   且不输出任何内容。于是：
#     - 版本探测拿到空 → 界面显示 "Python 未知"
#     - 依赖探测失败 → 四个 pip 源全部 "退出码 9009"
#   电脑上其实装了 Python，只是不在 PATH 里。
#
# 所以不能只看 Get-Command python，必须逐个候选真正执行一次验证。
#
# 候选顺序：$env:MHW_PYTHON（手动覆盖）→ py -3 启动器 → PATH 里的 python/python3
#          → 注册表 PythonCore → 常见安装目录。
# 每个候选都用 `-c "import sys;print(...)"` 实测，退出码 0 且能打印版本号才算数。

function Test-PythonExe {
    param([string]$Exe)
    if (-not $Exe) { return $null }
    if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { return $null }
    try {
        $fi = Get-Item -LiteralPath $Exe -ErrorAction Stop
        if ($fi.Length -eq 0) { return $null }      # Store 占位符就是 0 字节
    } catch { return $null }
    $r = Invoke-Native -Exe $Exe -Arguments @("-c", "import sys;print('%d.%d'%sys.version_info[:2])")
    if ($r.ExitCode -ne 0) { return $null }
    foreach ($line in $r.Output) {
        $t = ([string]$line).Trim()
        if ($t -match '^\d+\.\d+$') { return $t }
    }
    return $null
}

function Get-PythonCandidates {
    $cands = New-Object System.Collections.ArrayList

    # 0) 手动覆盖：$env:MHW_PYTHON = 完整 python.exe 路径
    if ($env:MHW_PYTHON) { [void]$cands.Add($env:MHW_PYTHON.Trim().Trim('"')) }

    # 1) py 启动器：python.org 安装包默认装到 C:\Windows\py.exe，即使没勾 Add to PATH 也在
    $pyLauncher = Get-Command py -ErrorAction SilentlyContinue
    if ($pyLauncher) {
        $r = Invoke-Native -Exe $pyLauncher.Source -Arguments @("-3", "-c", "import sys;print(sys.executable)")
        if ($r.ExitCode -eq 0) {
            foreach ($l in $r.Output) {
                $t = ([string]$l).Trim()
                if ($t -and ($t -like "*python*.exe")) { [void]$cands.Add($t) }
            }
        }
    }

    # 2) PATH 里的 python / python3（可能是 0 字节 Store 占位符，交给 Test-PythonExe 过滤）
    foreach ($name in @("python", "python3")) {
        foreach ($c in @(Get-Command $name -All -ErrorAction SilentlyContinue)) {
            $p = $null
            if ($c.PSObject.Properties['Path'] -and $c.Path) { $p = $c.Path } else { $p = $c.Source }
            if ($p) { [void]$cands.Add($p) }
        }
    }

    # 3) 注册表 PythonCore（python.org 安装包会写 InstallPath；版本号降序）
    foreach ($hive in @("HKCU:\Software\Python\PythonCore",
                        "HKLM:\Software\Python\PythonCore",
                        "HKLM:\Software\WOW6432Node\Python\PythonCore")) {
        if (-not (Test-Path $hive)) { continue }
        foreach ($k in @(Get-ChildItem $hive -ErrorAction SilentlyContinue | Sort-Object PSChildName -Descending)) {
            $ip = Join-Path $k.PSPath "InstallPath"
            $dir = $null
            try { $dir = (Get-ItemProperty -LiteralPath $ip -ErrorAction Stop).'(default)' } catch { }
            if ($dir) { [void]$cands.Add((Join-Path $dir "python.exe")) }
        }
    }

    # 4) 常见安装目录（含 Microsoft Store 装出来的真实 Python 包目录）
    $globs = @(
        (Join-Path $env:LOCALAPPDATA "Programs\Python\Python3*\python.exe"),
        "C:\Program Files\Python3*\python.exe",
        "C:\Program Files (x86)\Python3*\python.exe",
        "C:\Python3*\python.exe",
        (Join-Path $env:LOCALAPPDATA "Microsoft\WindowsApps\PythonSoftwareFoundation.Python.*\python.exe"),
        "C:\ProgramData\anaconda3\python.exe",
        (Join-Path $env:USERPROFILE "anaconda3\python.exe"),
        (Join-Path $env:USERPROFILE "miniconda3\python.exe")
    )
    foreach ($g in $globs) {
        foreach ($f in @(Get-Item -Path $g -ErrorAction SilentlyContinue | Sort-Object FullName -Descending)) {
            if ($f -and $f.Length -gt 0) { [void]$cands.Add($f.FullName) }
        }
    }

    return @($cands | Select-Object -Unique)
}

# 返回可用的 python.exe 完整路径；找不到返回 $null。
# 成功后 $script:PYTHON_EXE / $script:PYTHON_VERSION 可用。
function Get-PythonExe {
    if ($script:PYTHON_EXE -and (Test-Path -LiteralPath $script:PYTHON_EXE)) {
        return $script:PYTHON_EXE
    }
    $script:PYTHON_EXE = $null
    $script:PYTHON_VERSION = $null
    $script:PYTHON_SEEN = @()
    $lowVersion = $null
    $lowExe = $null
    foreach ($c in (Get-PythonCandidates)) {
        if (-not $c) { continue }
        $v = Test-PythonExe $c
        if (-not $v) { $script:PYTHON_SEEN += $c; continue }
        $parts = $v.Split('.')
        $major = [int]$parts[0]; $minor = [int]$parts[1]
        # 依赖包（h2 等）要求 Python >= 3.9；优先选满足的
        if ($major -gt 3 -or ($major -eq 3 -and $minor -ge 9)) {
            $script:PYTHON_EXE = $c
            $script:PYTHON_VERSION = $v
            return $c
        }
        if (-not $lowExe) { $lowExe = $c; $lowVersion = $v }
        $script:PYTHON_SEEN += $c
    }
    if ($lowExe) {
        $script:PYTHON_EXE = $lowExe
        $script:PYTHON_VERSION = $lowVersion
        return $lowExe
    }
    return $null
}

# 找不到 Python 时的诊断文案（返回字符串数组）
function Get-PythonNotFoundHelp {
    $lines = @()
    $lines += "找不到可用的 Python 解释器。"
    $lines += "  已检查：py 启动器、PATH 里的 python/python3、注册表 PythonCore、常见安装目录。"
    $alias = Join-Path $env:LOCALAPPDATA "Microsoft\WindowsApps\python.exe"
    if (Test-Path -LiteralPath $alias) {
        $lines += "  注意：PATH 里的 python 是 Microsoft Store 的 0 字节占位符（执行返回 9009），不是真正的 Python。"
    }
    $lines += "  解决办法（任选其一）："
    $lines += "    1) 重装 Python（python.org），安装时勾选 Add python.exe to PATH"
    $lines += "    2) 把已安装的 Python 目录加入 PATH（通常是 %LOCALAPPDATA%\Programs\Python\Python3xx\）"
    $lines += "    3) 设置 -> 应用 -> 高级应用设置 -> 应用执行别名，关闭 python.exe / python3.exe 后重开本窗口"
    return $lines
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
# 解释器走 Get-PythonExe 解析（跳过 Microsoft Store 的 0 字节占位符，见上方说明）
function Invoke-Python {
    param(
        [string[]]$Arguments = @()
    )
    $exe = Get-PythonExe
    if (-not $exe) {
        return @{ Output = @("找不到可用的 Python 解释器（PATH 里的 python 可能是 Microsoft Store 的 0 字节占位符，退出码 9009）"); ExitCode = 9009 }
    }
    return Invoke-Native -Exe $exe -Arguments $Arguments `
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

# ---- Steam 模拟层（steamclient 模式）----
#
# 生成 ColdClientLoader.ini、部署 steam_settings（手柄映射）、启动 loader
# 这三件事既被菜单 [5]（steam.ps1）使用，也被「启动游戏.cmd」一键入口
# （launch.ps1）使用。只在这里实现一份，避免两个入口的行为走偏。

# steamclient 模式相关路径（目录里放 gse_fork 的二进制）
function Get-SteamClientMode {
    $dir = Join-Path (Get-KitPaths).Steam "steamclient_mode"
    return [PSCustomObject]@{
        Dir      = $dir
        Loader   = Join-Path $dir "steamclient_loader_x64.exe"
        Dll64    = Join-Path $dir "steamclient64.dll"
        Ini      = Join-Path $dir "ColdClientLoader.ini"
        Template = Join-Path $dir "ColdClientLoader.ini.template"
        Settings = Join-Path $dir "steam_settings"
    }
}

# 生成 ColdClientLoader.ini（用模板 + 当前游戏路径）
# 返回 $true 表示 ini 已就绪
function Initialize-ColdClientIni([string]$GameDir) {
    $sc = Get-SteamClientMode
    if (-not (Test-Path $sc.Template)) {
        # 没有模板时退化为内置内容，保证新机器也能生成
        $tplText = @"
[SteamClient]
Exe=__GAME_EXE__
ExeRunDir=__GAME_DIR__
ExeCommandLine=
AppId=3065170
SteamClientDll=steamclient.dll
SteamClient64Dll=steamclient64.dll

[Injection]
ForceInjectSteamClient=0
ForceInjectGameOverlayRenderer=0
DllsToInjectFolder=
IgnoreInjectionError=1
IgnoreLoaderArchDifference=0

[Persistence]
Mode=0

[Debug]
ResumeByDebugger=0
"@
    } else {
        $tplText = Get-Content $sc.Template -Raw
    }

    $exe  = Join-Path $GameDir "MonsterHunterWilds.exe"
    $text = $tplText -replace '__GAME_EXE__', $exe -replace '__GAME_DIR__', $GameDir
    # loader 对 ANSI/ASCII 最稳，路径里中文用默认编码也能被读
    Set-Content -Path $sc.Ini -Value $text -Encoding Default
    return (Test-Path $sc.Ini)
}

# 部署 steam_settings（含 SteamInput 手柄映射）
#
# 为什么必须放在 steamclient64.dll 旁边而不是游戏目录：
#   gse_fork 的 Local_Storage::get_game_settings_path() = get_program_path() + "steam_settings\"
#   get_full_program_path() 只认 GseAppPath 环境变量，而 ColdClientLoader 不设置它，
#   于是回退到 get_full_lib_path()（steamclient64.dll 自身路径）的父目录。
#   放在游戏目录完全无效 —— 这是手柄失灵的根因。
#
# 手柄为什么需要它：
#   Steam_Controller 构造时 disabled = !enabled && action_handles.empty()
#   action_handles 来自 steam_settings\controller\*.txt
#   两者都缺 -> disabled=true -> GetConnectedControllers() 返回 0 -> 手柄完全无响应
function Initialize-SteamSettings([string]$GameDir) {
    $sc = Get-SteamClientMode
    $dst     = $sc.Settings
    $dstCtrl = Join-Path $dst "controller"
    $srcTpl  = Join-Path $sc.Dir "steam_settings.template"

    if (-not (Test-Path $dstCtrl)) {
        New-Item -ItemType Directory -Force -Path $dstCtrl | Out-Null
    }

    # 1) 动作集映射：优先用模板，缺失时用内置内容兜底
    $dstCtrlFile = Join-Path $dstCtrl "controls.txt"
    if (Test-Path $dstCtrlFile) {
        Write-Info "  controller\controls.txt 已存在，保留不覆盖"
    } else {
        $srcCtrlFile = Join-Path $srcTpl "controller\controls.txt"
        if (Test-Path $srcCtrlFile) {
            Copy-Item $srcCtrlFile $dstCtrlFile -Force
        } else {
            $builtin = @"
AxisL=LJOY=joystick_move
AxisR=RJOY=joystick_camera
AnalogL=LTRIGGER=trigger
AnalogR=RTRIGGER=trigger
RDown=A
RRight=B
RLeft=X
RUp=Y
LUp=DUP
LDown=DDOWN
LRight=DRIGHT
LLeft=DLEFT
LStickPush=LSTICK
RStickPush=RSTICK
LTrigTop=LBUMPER
RTrigTop=RBUMPER
CLeft=BACK
CRight=START
"@
            Set-Content -Path $dstCtrlFile -Value $builtin -Encoding UTF8
        }
        Write-Ok "  已写入 controller\controls.txt"
    }

    # 2) configs.app.ini：必须含 steam_input=1
    $dstIni = Join-Path $dst "configs.app.ini"
    if (-not (Test-Path $dstIni)) {
        $srcIni = Join-Path $srcTpl "configs.app.ini"
        if (Test-Path $srcIni) {
            Copy-Item $srcIni $dstIni -Force
        } else {
            Set-Content -Path $dstIni -Encoding UTF8 -Value @"
[app::controller]
steam_input=1
type=

[app::general]
is_beta_branch=0
branch_name=public
"@
        }
        Write-Ok "  已写入 configs.app.ini (steam_input=1)"
    } elseif (-not (Select-String -Path $dstIni -Pattern '^\s*steam_input\s*=\s*1' -Quiet)) {
        Write-Warn2 "  configs.app.ini 存在但未启用 steam_input=1，手柄会失灵"
        Write-Info  ("  请手动在该文件 [app::controller] 段加入: steam_input=1")
    } else {
        Write-Info "  configs.app.ini 已启用 steam_input，保留不覆盖"
    }

    # 3) steam_appid.txt（loader 从这里读 AppId）
    $appidFile = Join-Path $dst "steam_appid.txt"
    if (-not (Test-Path $appidFile)) {
        Set-Content -Path $appidFile -Value "3065170" -NoNewline -Encoding ASCII
        Write-Ok "  已写入 steam_appid.txt"
    }

    return ((Test-Path $dstCtrlFile) -and (Test-Path $dstIni))
}

# 启动 steamclient_loader_x64.exe，处理 SmartScreen / MOTW 拦截
#
# 背景：从 GitHub 下载的 ZIP 解压后，其中的 .exe 会带 Zone.Identifier 备用数据流
# （Mark of the Web，ZoneId=3 表示来自 Internet）。这种文件被启动时 Windows 会走
# SmartScreen 校验，未签名程序会被拦下，Start-Process 直接抛出：
#   "This command cannot be run due to the error: The operation was canceled by the user."
# 对应 Win32 错误码 ERROR_CANCELLED (1223)。实测可 100% 复现。
#
# loader 的清单是 asInvoker（不需要提权），所以这不是 UAC 问题，Unblock 即可。
# 处理顺序：
#   1) 先解除 MOTW（Unblock-File），这是根治
#   2) 仍失败则回退到 cmd /c 启动（cmd 不经过 SmartScreen 的 shell 执行路径）
#   3) 再失败则给出可操作的手动指引
function Start-ScLoader {
    $sc = Get-SteamClientMode
    if (-not (Test-Path $sc.Loader)) {
        Write-Err2 ("找不到 loader: " + $sc.Loader)
        return $false
    }

    # 1) 解除 Mark of the Web。Unblock-File 对无 MOTW 的文件是无害的。
    $unblocked = $false
    try {
        $hasMotw = $null -ne (Get-Item $sc.Loader -Stream Zone.Identifier -ErrorAction SilentlyContinue)
        if ($hasMotw) {
            Unblock-File -Path $sc.Loader -ErrorAction Stop
            Write-Ok "已解除 loader 的网络来源标记（SmartScreen 拦截原因）"
            $unblocked = $true
        }
    } catch {
        Write-Warn2 "解除网络来源标记失败，将尝试回退启动方式。"
    }

    # 2) 正常启动
    try {
        Start-Process $sc.Loader -WorkingDirectory $sc.Dir -ErrorAction Stop
        return $true
    } catch {
        $msg = $_.Exception.Message
        Write-Warn2 ("直接启动失败：" + $msg)

        # 3) 回退：经 cmd 启动。cmd 的 CreateProcess 路径不触发 SmartScreen 拦截。
        try {
            Start-Process -FilePath "cmd.exe" `
                          -ArgumentList ("/c `"" + $sc.Loader + "`"") `
                          -WorkingDirectory $sc.Dir -ErrorAction Stop
            Write-Ok "已通过 cmd 回退方式启动"
            return $true
        } catch {
            Write-Err2 ("回退启动也失败：" + $_.Exception.Message)
        }
    }

    # 4) 都失败时给出可操作指引，而不是只抛一个英文错误
    Write-Info ""
    Write-Warn2 "可能是 Windows SmartScreen 拦截了未签名的 loader。请手动处理其一："
    Write-Info  ("  1) 解除标记后重试：")
    Write-Info  ("     Unblock-File '" + $sc.Loader + "'")
    Write-Info  ("  2) 资源管理器里右键 loader -> 属性 -> 勾选「解除锁定」-> 确定")
    Write-Info  ("  3) 直接双击运行：")
    Write-Info  ("     " + $sc.Loader)
    Write-Info  ("     （工作目录必须是 " + $sc.Dir + "）")
    if ($unblocked) {
        Write-Info "  已解除过标记仍失败，可能是杀毒软件拦截，请查看其隔离记录。"
    }
    return $false
}

# steamclient 模式就绪判断：loader + dll 必须有，ini 可以现生成
#
# ⚠ 必须每次现算，不能只在脚本加载时算一次。
# 真实反馈：用户「复制文件到目录 → 回菜单选 [1] 检查」仍报缺文件，
# 必须退出脚本重进才正常。原因就是缓存进了变量：
# 脚本一进来就求值一次，之后菜单循环里 [1]/[2] 一直用这个旧值，
# 用户中途补的文件在本次会话里永远看不到。
function Get-ScState([string]$GameDir) {
    $sc = Get-SteamClientMode
    $hasBinaries = (Test-Path $sc.Loader) -and (Test-Path $sc.Dll64)
    if ($hasBinaries -and -not (Test-Path $sc.Ini) -and $GameDir) {
        [void](Initialize-ColdClientIni $GameDir)
    }
    return @{
        HasBinaries = $hasBinaries
        Ready       = $hasBinaries -and (Test-Path $sc.Ini)
    }
}

# 起桩：停掉旧桩 -> 启动 -> 等 3 秒 -> 验证
# 返回 @{ Ok = <bool>; Pid = <int|null>; Error = <string> }
#
# 与 start.ps1 里那段等价，但 start.ps1 还额外做证书自检与 selftest，
# 一键启动不需要那些输出，所以只共用这里的核心动作。
function Start-StubServer {
    param([string[]]$ExtraArguments = @())

    $P = Get-KitPaths
    $old = Get-StubPid
    if ($old) {
        Stop-Process -Id $old -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
    }

    $stubPy = Join-Path $P.Stub "stub_server.py"
    if (-not (Test-Path $stubPy)) {
        return @{ Ok = $false; Pid = $null; Error = ("缺少 " + $stubPy) }
    }

    $pyExe = Get-PythonExe
    if (-not $pyExe) {
        return @{ Ok = $false; Pid = $null; Error = "找不到可用的 Python 解释器" }
    }

    New-Item -ItemType Directory -Force -Path $P.Logs | Out-Null
    $out = Join-Path $P.Logs "server.out"
    $err = Join-Path $P.Logs "server.err"

    $a = @(('"' + $stubPy + '"'), "--host", $script:STUB_HOST, "--port", $script:STUB_PORT) + $ExtraArguments
    try {
        $proc = Start-Process -FilePath $pyExe -ArgumentList $a -WindowStyle Hidden `
                -RedirectStandardOutput $out -RedirectStandardError $err -PassThru -ErrorAction Stop
    } catch {
        return @{ Ok = $false; Pid = $null; Error = $_.Exception.Message }
    }

    Start-Sleep -Seconds 3
    if (Test-StubRunning) { return @{ Ok = $true; Pid = $proc.Id; Error = "" } }

    $msg = "桩启动后没有在预期地址监听"
    $owner = Get-StubPortOwner
    if ($owner) { $msg = (Get-StubAddress) + " 被 " + $owner + " 占用" }
    return @{ Ok = $false; Pid = $null; Error = $msg }
}

function Write-Head([string]$text) {
    Write-Host ""
    Write-Host ("=== " + $text + " ===") -ForegroundColor Cyan
}

function Write-Ok([string]$text)   { Write-Host ("  [OK]   " + $text) -ForegroundColor Green }
function Write-Warn2([string]$text){ Write-Host ("  [注意] " + $text) -ForegroundColor Yellow }
function Write-Err2([string]$text) { Write-Host ("  [失败] " + $text) -ForegroundColor Red }
function Write-Info([string]$text) { Write-Host ("  " + $text) }
