param([string]$GameDir)

. (Join-Path $PSScriptRoot "common.ps1")
$P = Get-KitPaths

Write-Head "一键安装"

# ---- 1. Python 与依赖 ----
Write-Info "[1/4] 检查 Python 运行时"
$py = Get-Command python -ErrorAction SilentlyContinue
if (-not $py) {
    Write-Err2 "找不到 python。请先安装 Python 3.11+ 并加入 PATH。"
    return
}
$ver = (python -c "import sys;print('%d.%d'%sys.version_info[:2])" 2>$null)
Write-Ok ("Python " + $ver + "  " + $py.Source)

$depsOk = (python -c "import msgpack, h2, cryptography;print('ok')" 2>$null) -eq "ok"
if (-not $depsOk) {
    Write-Warn2 "缺少依赖（msgpack / h2 / cryptography），尝试安装 ..."
    python -m pip install --quiet msgpack h2 cryptography 2>&1 | Out-Null
    $depsOk = (python -c "import msgpack, h2, cryptography;print('ok')" 2>$null) -eq "ok"
}
if ($depsOk) { Write-Ok "Python 依赖就绪（msgpack, h2, cryptography）" } else { Write-Err2 "依赖安装失败；桩至少需要 msgpack，签发证书需要 cryptography" }

# ---- 2. 证书 ----
Write-Info "[2/4] 生成/复用证书"
$mk = Join-Path $P.Certs "make_certs.py"
if (-not (Test-Path $mk)) { Write-Err2 ("缺少 " + $mk); return }
python $mk 2>&1 | ForEach-Object { Write-Host ("    " + $_) -ForegroundColor DarkGray }

$defCrt = Join-Path $P.Certs "leaf\_default.crt"
$defKey = Join-Path $P.Certs "leaf\_default.key"
if ((Test-Path $defCrt) -and (Test-Path $defKey)) {
    Write-Ok "_default 兜底证书就绪（无 SNI 连接用，SAN 含回环 IP）"
} else {
    Write-Warn2 "缺少 _default 证书，稍后启动时会再尝试自动签发"
}

# ---- 3. 根证书 ----
Write-Info "[3/4] 安装根证书到 CurrentUser\Root"
$caPath = Join-Path $P.Certs "ca\rootCA.crt"
if (Test-CaInstalled) {
    Write-Ok "根证书已在信任列表"
} elseif (Test-Path $caPath) {
    certutil -addstore -user Root $caPath 2>&1 | Out-Null
    if (Test-CaInstalled) { Write-Ok "已安装根证书" }
    else { Write-Err2 "安装失败，请手动运行 install_ca.ps1" }
} else { Write-Err2 ("找不到 " + $caPath) }

# ---- 4. hosts（需要管理员）----
Write-Info "[4/4] 配置 hosts 重定向"
if (Test-HostsConfigured) {
    Write-Ok "hosts 已配置（13 个域名）"
} else {
    $hs = Join-Path $P.Tools "install_hosts.ps1"
    if (-not (Test-Path $hs)) { Write-Err2 ("缺少 " + $hs); return }
    Write-Warn2 "需要管理员权限写入 hosts，稍后会弹 UAC，请点「是」"
    Start-Sleep -Milliseconds 600
    try {
        Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',"`"$hs`"" -Wait -ErrorAction Stop
        Start-Sleep -Seconds 1
        if (Test-HostsConfigured) { Write-Ok "hosts 已写入" }
        else { Write-Err2 "hosts 写入未生效，可手动运行 tools\install_hosts.ps1" }
    } catch {
        Write-Err2 ("UAC 被拒绝或失败：" + $_.Exception.Message)
        Write-Info "可手动以管理员身份运行："
        Write-Info ("    powershell -ExecutionPolicy Bypass -File `"" + $hs + "`"")
    }
}

# ---- 收尾 ----
Write-Head "安装结果"
Write-Info ("证书 : " + $(if (Test-CaInstalled) { "OK" } else { "未完成" }))
Write-Info ("hosts: " + $(if (Test-HostsConfigured) { "OK" } else { "未完成" }))
Write-Info ""
Write-Head "下一步（按顺序做）"
Write-Info "  1) 回主菜单选 [2]  ——  只起桩，不会启动游戏"
Write-Info "  2) 回主菜单选 [5]  ——  Steam 伪装"
Write-Info "        先选 [1] 检查 steamclient 配置"
Write-Info "        再选 [2] 用 steamclient 模式启动游戏"
Write-Info ""
Write-Info "  为什么不直接双击游戏 exe：游戏用的是原版 steam_api64.dll，"
Write-Info "  直接跑会走真实 Steam 认证，而 OBT 的 AppID 已关服 —— 会早期崩溃，"
Write-Info "  桩连一个请求都收不到。必须走 steamclient 注入模式绕过认证。"
