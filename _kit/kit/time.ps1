param([switch]$Fix)

. (Join-Path $PSScriptRoot "common.ps1")
$P = Get-KitPaths
$routesPath = Join-Path $P.Stub "routes.json"

# Windows PowerShell 5.1 没有 [Convert]::FromHexString（.NET 5+ 才有），这里自己实现
function ConvertFrom-HexString([string]$hex) {
    if (-not $hex) { return [byte[]]@() }
    $hex = $hex -replace '[\s-]', ''
    if ($hex.Length % 2 -ne 0) { throw "十六进制长度不是偶数" }
    $bytes = New-Object byte[] ($hex.Length / 2)
    for ($i = 0; $i -lt $bytes.Length; $i++) {
        $bytes[$i] = [Convert]::ToByte($hex.Substring($i * 2, 2), 16)
    }
    return $bytes
}

Write-Head "时间与 OBT 体检"

if (-not (Test-Path $routesPath)) { Write-Err2 ("找不到 " + $routesPath); return }

$routes = Get-Content $routesPath -Raw -Encoding UTF8 | ConvertFrom-Json
$now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
Write-Info ("当前 UTC 时间戳: " + $now + "   (" + (Get-Date).ToString("yyyy-MM-dd HH:mm:ss") + " 本地)")

# ---------- 1. OBT 窗口 ----------
Write-Info ""
Write-Info "[1] OBT 有效期 (system.json -> custom_property)"
$cp = $null
try {
    $sj = $routes.'hjm.rebe.capcom.com'.'/systems/EAR-BX-WW/00010000/system.json'.GET.body
    if ($sj.custom_property) {
        $json = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($sj.custom_property))
        $cp = $json | ConvertFrom-Json
    }
} catch { }

if ($cp) {
    $st = [int64]$cp.obt_info.start_time
    $et = [int64]$cp.obt_info.end_time
    Write-Info ("    start_time = " + $st + "   " + ([DateTimeOffset]::FromUnixTimeSeconds($st).ToString("yyyy-MM-dd HH:mm")))
    Write-Info ("    end_time   = " + $et + "   " + ([DateTimeOffset]::FromUnixTimeSeconds($et).ToString("yyyy-MM-dd HH:mm")))
    if ($et -gt $now + 86400 * 365) { Write-Ok "OBT 窗口远期有效（与时区无关）" }
    else { Write-Warn2 "OBT 窗口即将到期，建议修复（选 -Fix）" }
    if ($cp.url.api) { Write-Info ("    api  = " + $cp.url.api) }
    if ($cp.url.notify) { Write-Info ("    notify = " + $cp.url.notify) }
} else {
    Write-Warn2 "读不到 custom_property"
}

# ---------- 2. JWT 过期 ----------
Write-Info ""
Write-Info "[2] 令牌有效期 (rebe_token)"
$jwtFound = 0
foreach ($hp in @(
    @("mtm.rebe.capcom.com", "/v1/steam-steam/sign/EAR-BX-WW", "POST"),
    @("mtm.rebe.capcom.com", "/v1/token/refresh/", "GET")
)) {
    $host0, $path0, $m0 = $hp
    $node = $routes.$host0.$path0.$m0
    if (-not $node -or -not $node.body.__raw_hex) { continue }
    $raw = ConvertFrom-HexString $node.body.__raw_hex
    $txt = [Text.Encoding]::UTF8.GetString($raw)
    if ($txt -match '"rebe_token"\s*:\s*"([^"]+)"') {
        $tok = $Matches[1]
        $parts = $tok.Split(".")
        if ($parts.Count -eq 3) {
            $payloadB64 = $parts[1].Replace("-", "+").Replace("_", "/")
            switch ($payloadB64.Length % 4) { 2 { $payloadB64 += "==" } 3 { $payloadB64 += "=" } }
            try {
                $payload = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payloadB64)) | ConvertFrom-Json
                $exp = [int64]$payload.exp
                $dt = [DateTimeOffset]::FromUnixTimeSeconds($exp).ToString("yyyy-MM-dd HH:mm")
                Write-Info ("    " + $path0)
                Write-Info ("       exp = " + $exp + "  (" + $dt + ")")
                if ($exp -gt $now) { Write-Ok "       有效" } else { Write-Warn2 "       已过期，建议修复（选 -Fix）" }
                $jwtFound++
            } catch { Write-Warn2 ("       payload 解析失败") }
        }
    }
}
if ($jwtFound -eq 0) { Write-Warn2 "routes 里没找到 rebe_token" }

# ---------- 3. 响应里的窗口字段 ----------
Write-Info ""
Write-Info "[3] 响应体里的时间窗口"
$dryRes = Invoke-Python -Arguments @((Join-Path $P.Tools "normalize_time.py"), "--dry-run")
$dry = $dryRes.Output
$summary = $dry | Select-String -Pattern "dry-run|共|已安全化" | Select-Object -Last 1
if ($summary) { Write-Info ("    " + $summary.Line.Trim()) }
if (($dry -join "`n") -match "共 0 处") { Write-Ok "没有过期窗口需要处理" }

# ---------- 4. 桩的 Date 头 ----------
Write-Info ""
Write-Info "[4] 服务桩 Date 头（防止客户端做时间同步校验失败的兜底）"
$serverPy = Join-Path $P.Stub "stub_server.py"
if (Test-Path $serverPy) {
    $hasDate = (Get-Content $serverPy -Raw -Encoding UTF8) -match "http_date\(\)"
    if ($hasDate) { Write-Ok "已启用（返回真实 UTC 日期）" }
    else { Write-Warn2 "未启用，建议在 build_http1 里加 Date 头" }
}

# ---------- 修复 ----------
if ($Fix) {
    Write-Head "执行修复"
    Write-Info "  1) 安全化时间窗口"
    $ntRes = Invoke-Python -Arguments @((Join-Path $P.Tools "normalize_time.py"))
    $ntRes.Output | ForEach-Object { Write-Host ("     " + $_) -ForegroundColor DarkGray }
    Write-Info "  2) 刷新 JWT"
    $rtRes = Invoke-Python -Arguments @((Join-Path $P.Tools "refresh_tokens.py"))
    $rtRes.Output | ForEach-Object { Write-Host ("     " + $_) -ForegroundColor DarkGray }
    Write-Ok "修复完成。若桩正在运行，routes.json 是热重载的，无需重启。"
} else {
    Write-Head "提示"
    Write-Info "体检通过就不用动。发现问题时回到菜单选 [6] 并输入 -Fix，或直接运行："
    Write-Info ('    powershell -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" -Fix')
}
