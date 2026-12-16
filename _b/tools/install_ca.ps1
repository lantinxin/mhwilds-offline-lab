# 把本地 CA 装进「当前用户」的根证书存储（游戏用 Windows 证书链校验时生效）
#
# 说明：certutil -addstore -user 写的是当前用户的 Root 存储，普通权限即可，
# 不需要管理员。下面这段提权检查是为了兼容某些受限环境（组策略锁定了
# 用户证书存储写入），正常情况会直接通过。
$ErrorActionPreference = "Stop"

$caPath = Join-Path (Split-Path $PSScriptRoot -Parent) "certs\ca\rootCA.crt"

$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$pr = New-Object Security.Principal.WindowsPrincipal($id)
if (-not $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "提示：当前不是管理员。写入用户根证书存储通常不需要管理员，" -ForegroundColor Yellow
    Write-Host "      如果下面 certutil 报拒绝访问，请用管理员身份重跑本脚本。" -ForegroundColor Yellow
}

if (-not (Test-Path $caPath)) {
    Write-Host ("找不到 CA：" + $caPath + "`n先跑 python _b/certs/make_certs.py") -ForegroundColor Red
    exit 1
}

Write-Host ("安装 CA -> " + $caPath)
certutil -addstore -user Root $caPath
if ($LASTEXITCODE -ne 0) {
    Write-Host "certutil 返回非 0，安装可能失败。" -ForegroundColor Red
    exit $LASTEXITCODE
}

Write-Host "`n当前用户根证书存储中的本 CA：" -ForegroundColor Green
$certs = Get-ChildItem Cert:\CurrentUser\Root | Where-Object { $_.Subject -like "*MHWilds Beta Offline*" }
foreach ($c in $certs) {
    Write-Host ("  {0}  {1}  {2}" -f $c.Thumbprint, $c.Subject, $c.NotAfter)
}

Write-Host "`n提示：如果游戏使用内置 CA bundle（libcurl/自编译信任链），系统存储不生效，"
Write-Host "      需要在游戏侧绕过校验（下一阶段处理）。"
