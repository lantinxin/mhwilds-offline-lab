# 安全切换服务桩模式：online（转发+录制） / offline（纯本地回放）
# 关键保护：游戏进程在跑时拒绝切换，避免掐断正在使用的连接池（会报 S9052）
#
# 用法：
#   powershell -ExecutionPolicy Bypass -File _b\tools\switch_mode.ps1 online
#   powershell -ExecutionPolicy Bypass -File _b\tools\switch_mode.ps1 offline
#   powershell -ExecutionPolicy Bypass -File _b\tools\switch_mode.ps1 status
#   powershell -ExecutionPolicy Bypass -File _b\tools\switch_mode.ps1 online -Force

param(
    [Parameter(Position = 0)][string]$Mode = "status",
    [switch]$Force
)

$ErrorActionPreference = "Stop"
$B = Split-Path $PSScriptRoot -Parent          # _b
$server = Join-Path $B "stub\stub_server.py"
$out = Join-Path $B "logs\server.out"
$err = Join-Path $B "logs\server.err"

# 复用 _kit\kit\common.ps1 的 Python 定位（跳过 Microsoft Store 的 0 字节占位符）
$pyExe = "python"
$common = Join-Path (Split-Path $B -Parent) "_kit\kit\common.ps1"
if (Test-Path $common) {
    . $common
    $resolved = Get-PythonExe
    if ($resolved) { $pyExe = $resolved }
    else {
        Write-Host "找不到可用的 Python 解释器：" -ForegroundColor Red
        Get-PythonNotFoundHelp | ForEach-Object { Write-Host ("  " + $_) -ForegroundColor Yellow }
        exit 1
    }
}

# 桩的监听地址来自 _b\stub\bind.conf（与 install_hosts.ps1 写入的 IP 一致）
$StubHost = "127.0.0.1"
$StubPort = 443
$bindConf = Join-Path $B "stub\bind.conf"
if (Test-Path $bindConf) {
    foreach ($line in (Get-Content $bindConf -Encoding UTF8)) {
        $t = $line.Trim()
        if (-not $t -or $t.StartsWith("#")) { continue }
        $parts = $t -split '\s+'
        if ($parts.Count -ge 1 -and $parts[0]) { $StubHost = $parts[0] }
        if ($parts.Count -ge 2) {
            $n = 0
            if ([int]::TryParse($parts[1], [ref]$n) -and $n -gt 0 -and $n -lt 65536) { $StubPort = $n }
        }
        break
    }
}

function Test-StubProcess([int]$procId) {
    if (-not $procId) { return $false }
    try {
        $p = Get-CimInstance Win32_Process -Filter ("ProcessId=" + $procId) -ErrorAction Stop
    } catch {
        return $false
    }
    if (-not $p -or -not $p.CommandLine) { return $false }
    return ($p.CommandLine -match 'stub_server\.py')
}

function Get-StubPid {
    # 按命令行精确找桩，避免误杀占用 443 的其它程序
    $procs = Get-CimInstance Win32_Process -Filter "Name='python.exe' OR Name='python3.exe'" -ErrorAction SilentlyContinue |
             Where-Object { $_.CommandLine -and $_.CommandLine -match 'stub_server\.py' }
    if ($procs) { return ($procs | Select-Object -First 1).ProcessId }

    $c = Get-NetTCPConnection -LocalPort $StubPort -State Listen -ErrorAction SilentlyContinue |
         Where-Object { $_.LocalAddress -eq $StubHost } | Select-Object -First 1
    if ($c -and (Test-StubProcess $c.OwningProcess)) { return $c.OwningProcess }
    return $null
}

function Get-GameRunning {
    return [bool](Get-Process MonsterHunterWilds -ErrorAction SilentlyContinue)
}

function Stop-Stub {
    $stubPid = Get-StubPid
    if ($stubPid) {
        Stop-Process -Id $stubPid -Force -ErrorAction SilentlyContinue
        Write-Host ("  已停止桩进程 PID " + $stubPid)
        Start-Sleep -Seconds 2
    }
}

function Start-Stub([string]$m) {
    $stubArgs = @(('"' + $server + '"'), "--host", $StubHost, "--port", $StubPort)
    if ($m -eq "online") { $stubArgs += "--upstream-live" }
    New-Item -ItemType Directory -Force -Path (Split-Path $out -Parent) | Out-Null
    $proc = Start-Process -FilePath $pyExe -ArgumentList $stubArgs -WindowStyle Hidden `
         -RedirectStandardOutput $out -RedirectStandardError $err -PassThru
    Start-Sleep -Seconds 3
    Write-Host ("  已启动 (" + $m + ") PID " + $proc.Id + "  监听 " + $StubHost + ":" + $StubPort)
}

switch ($Mode.ToLower()) {
    "status" {
        $sp = Get-StubPid
        $gr = Get-GameRunning
        Write-Host ("桩进程    : " + $(if ($sp) { "运行中 PID $sp" } else { "未运行" }))
        Write-Host ("游戏进程  : " + $(if ($gr) { "运行中（切换会被拒绝，除非加 -Force）" } else { "未运行" }))
        if (Test-Path $out) {
            $last = Get-Content $out -Tail 40 | Select-String -Pattern "upstream  :" | Select-Object -Last 1
            if ($last) { Write-Host ("当前模式  : " + $last.Line.Trim()) }
        }
    }
    "online" {
        if ((Get-GameRunning) -and (-not $Force)) {
            Write-Host "游戏正在运行，切换会掐断连接池（曾导致 S9052）。" -ForegroundColor Yellow
            Write-Host "请先完全退出游戏，或加 -Force 强制切换。" -ForegroundColor Yellow
            exit 2
        }
        Write-Host "切换到 ONLINE（转发+录制真实服务器）" -ForegroundColor Cyan
        Stop-Stub
        Start-Stub "online"
        Get-Content $out -Tail 3 -ErrorAction SilentlyContinue
    }
    "offline" {
        if ((Get-GameRunning) -and (-not $Force)) {
            Write-Host "游戏正在运行，切换会掐断连接池（曾导致 S9052）。" -ForegroundColor Yellow
            Write-Host "请先完全退出游戏，或加 -Force 强制切换。" -ForegroundColor Yellow
            exit 2
        }
        Write-Host "切换到 OFFLINE（纯本地回放 routes.json）" -ForegroundColor Cyan
        Stop-Stub
        Start-Stub "offline"
        Get-Content $out -Tail 3 -ErrorAction SilentlyContinue
    }
    default {
        Write-Host "用法: switch_mode.ps1 [status|online|offline] [-Force]"
    }
}
