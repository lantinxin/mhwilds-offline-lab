param([string]$GameDir)

. (Join-Path $PSScriptRoot "common.ps1")
$P = Get-KitPaths

Write-Head "一键安装"

# ---- 1. Python 与依赖 ----
Write-Info "[1/4] 检查 Python 运行时"
# 不能用 Get-Command python 判断：Windows 默认在 PATH 里放了一个 0 字节的
# Microsoft Store 占位符（WindowsApps\python.exe），执行返回 9009。
# Get-PythonExe 会跳过它，回退到 py -3 / 注册表 / 常见安装目录（见 common.ps1）。
$pyExe = Get-PythonExe
if (-not $pyExe) {
    Write-Err2 "找不到可用的 python"
    Get-PythonNotFoundHelp | ForEach-Object { Write-Host ("    " + $_) -ForegroundColor Yellow }
    return
}

# 注意：这里一律走 Invoke-Native，不要直接 `python ... 2>$null`。
# 5.1 下原生程序的 stderr 会被当成终止错误抛出（详见 common.ps1 里 Invoke-Native 的注释），
# 而依赖缺失时 python 恰好会往 stderr 打 Traceback —— 正是最需要正常处理的那种情况。
$ver = $script:PYTHON_VERSION
if (-not $ver) { $ver = "未知" }
Write-Ok ("Python " + $ver + "  " + $pyExe)
if ($ver -ne "未知") {
    $vp = $ver.Split('.')
    if (([int]$vp[0] -lt 3) -or (([int]$vp[0] -eq 3) -and ([int]$vp[1] -lt 9))) {
        Write-Warn2 "Python 版本偏低（要求 3.11+），依赖可能装不上。建议装新版。"
    }
}

$importProbe = @("-c", "import msgpack, h2, cryptography;print('ok')")
$depsOk = Test-NativeOk -Exe $pyExe -Arguments $importProbe

# pip 本身缺失时先尝试自举（部分精简安装 / embeddable 包没有 pip）
if (-not $depsOk) {
    if (-not (Test-NativeOk -Exe $pyExe -Arguments @("-m", "pip", "--version"))) {
        Write-Warn2 "该 Python 没有 pip，尝试 ensurepip 自举 ..."
        $epRes = Invoke-Native -Exe $pyExe -Arguments @("-m", "ensurepip", "--upgrade")
        if (-not (Test-NativeOk -Exe $pyExe -Arguments @("-m", "pip", "--version"))) {
            Write-Err2 "pip 不可用（ensurepip 也失败）"
            $epRes.Output | Where-Object { $_.Trim() } | Select-Object -Last 5 | ForEach-Object {
                Write-Host ("      " + $_) -ForegroundColor DarkGray
            }
            Write-Info "  请用 python.org 的安装包重装 Python（勾选 pip 和 Add to PATH）。"
            return
        }
        Write-Ok "pip 已就绪"
    }
}

if (-not $depsOk) {
    Write-Warn2 "缺少依赖（msgpack / h2 / cryptography），尝试安装 ..."

    # 依次尝试：官方源 -> 阿里云 -> 腾讯云 -> 清华。
    # 换镜像不是"可选优化"：pip 默认走 pypi.org，国内经常连不上或超时，
    # 用户看到的往往就是一句 timeout 然后放弃。
    # 实测（2026-12-16）：阿里云与腾讯云稳定可用；清华源在本机网络下返回 403，
    # 所以排在最后，仅作兜底。
    $pipSources = @(
        @{ Name = "官方源";    Args = @() },
        @{ Name = "阿里云镜像"; Args = @("-i", "https://mirrors.aliyun.com/pypi/simple/") },
        @{ Name = "腾讯云镜像"; Args = @("-i", "https://mirrors.cloud.tencent.com/pypi/simple") },
        @{ Name = "清华镜像";   Args = @("-i", "https://pypi.tuna.tsinghua.edu.cn/simple") }
    )

    foreach ($src in $pipSources) {
        Write-Info ("  尝试 " + $src.Name + " ...")
        $pipArgs = @("-m", "pip", "install", "--disable-pip-version-check",
                     "--timeout", "20", "msgpack", "h2", "cryptography") + $src.Args
        $pipRes = Invoke-Native -Exe $pyExe -Arguments $pipArgs

        if (Test-NativeOk -Exe $pyExe -Arguments $importProbe) {
            $depsOk = $true
            Write-Ok ("  依赖已通过 " + $src.Name + " 安装完成")
            break
        }

        # 失败时只回显最后几行，避免刷屏；把完整原因留给用户判断
        $tail = $pipRes.Output | Where-Object { $_.Trim() } | Select-Object -Last 5
        if ($tail) {
            $tail | ForEach-Object { Write-Host ("      " + $_) -ForegroundColor DarkGray }
        }
        Write-Warn2 ("  " + $src.Name + " 未成功（退出码 " + $pipRes.ExitCode + "）")
        if ($pipRes.ExitCode -eq 9009) {
            Write-Warn2 "    退出码 9009 = 执行的 python 不是真正的解释器（多半是 Microsoft Store 占位符）"
            break
        }
    }
}

if ($depsOk) {
    Write-Ok "Python 依赖就绪（msgpack, h2, cryptography）"
} else {
    Write-Err2 "依赖安装失败；桩至少需要 msgpack，签发证书需要 cryptography"
    Write-Info ""
    Write-Info "  可以手动安装后重新运行本菜单："
    Write-Info "    python -m pip install msgpack h2 cryptography"
    Write-Info "  网络受限时改用镜像（阿里云，实测可用）："
    Write-Info "    python -m pip install -i https://mirrors.aliyun.com/pypi/simple/ msgpack h2 cryptography"
    Write-Info ""
    Write-Warn2 "继续执行会在「生成证书」一步失败。建议先解决依赖再往下走。"
    return
}

# ---- 2. 证书 ----
Write-Info "[2/4] 生成/复用证书"
$mk = Join-Path $P.Certs "make_certs.py"
if (-not (Test-Path $mk)) { Write-Err2 ("缺少 " + $mk); return }
$mkRes = Invoke-Python -Arguments @($mk)
$mkRes.Output | ForEach-Object { Write-Host ("    " + $_) -ForegroundColor DarkGray }
if ($mkRes.ExitCode -ne 0) {
    Write-Warn2 ("证书脚本退出码 " + $mkRes.ExitCode + "，下面检查产物是否仍然齐全")
}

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
    # certutil 成功时也会往 stderr 写提示，5.1 下同样会炸，必须走 Invoke-Native
    $cuRes = Invoke-Native -Exe "certutil" -Arguments @("-addstore", "-user", "Root", $caPath)
    if (Test-CaInstalled) { Write-Ok "已安装根证书" }
    else {
        Write-Err2 "安装失败，请手动运行 install_ca.ps1"
        $cuRes.Output | Where-Object { $_.Trim() } | Select-Object -Last 3 | ForEach-Object {
            Write-Host ("      " + $_) -ForegroundColor DarkGray
        }
    }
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
