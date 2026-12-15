# 从当前用户根证书存储移除本地 CA
# 必须以管理员身份运行
$ErrorActionPreference = "Stop"

$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$pr = New-Object Security.Principal.WindowsPrincipal($id)
if (-not $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "需要管理员权限。" -ForegroundColor Red
    exit 1
}

$certs = Get-ChildItem Cert:\CurrentUser\Root | Where-Object { $_.Subject -like "*MHWilds Beta Offline*" }
if (-not $certs) {
    Write-Host "没有找到本 CA。" -ForegroundColor Yellow
    exit 0
}

foreach ($c in $certs) {
    Write-Host ("移除 {0}  {1}" -f $c.Thumbprint, $c.Subject)
    $store = New-Object System.Security.Cryptography.X509Certificates.X509Store("Root", "CurrentUser")
    $store.Open("ReadWrite")
    $store.Remove($c)
    $store.Close()
}
Write-Host "完成。" -ForegroundColor Green
