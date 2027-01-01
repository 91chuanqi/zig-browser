# 从 NuGet 官方源取 Microsoft.Web.WebView2 的 x64 原生 Loader，放进 out/components/
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$dest = Join-Path $root 'out\components'
New-Item -ItemType Directory -Force -Path $dest | Out-Null

$indexUrl = 'https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/index.json'
Write-Host '[1/3] 查询版本列表 ...'
$versions = (Invoke-RestMethod $indexUrl).versions
$stable = $versions | Where-Object { $_ -notmatch '-' } | Select-Object -Last 1
if (-not $stable) { $stable = $versions | Select-Object -Last 1 }
Write-Host "      使用版本 $stable"

$nupkg = Join-Path $env:TEMP "webview2.$stable.nupkg"
$url = "https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/$stable/microsoft.web.webview2.$stable.nupkg"
Write-Host '[2/3] 下载 SDK 包 ...'
Invoke-WebRequest -Uri $url -OutFile $nupkg

Write-Host '[3/3] 提取 WebView2Loader.dll ...'
$tmp = Join-Path $env:TEMP "webview2_extract_$stable"
if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::ExtractToDirectory($nupkg, $tmp)

$candidates = @(
    'runtimes\win-x64\native\WebView2Loader.dll',
    'build\native\x64\WebView2Loader.dll',
    'build\native\x86\WebView2Loader.dll'
)
$src = $null
foreach ($c in $candidates) {
    $p = Join-Path $tmp $c
    if (Test-Path $p) { $src = $p; break }
}
if (-not $src) { throw '包里未找到 WebView2Loader.dll' }
Copy-Item $src (Join-Path $dest 'WebView2Loader.dll') -Force
$size = (Get-Item (Join-Path $dest 'WebView2Loader.dll')).Length
Write-Host "      OK: $dest\WebView2Loader.dll ($size B)"
Write-Host ''
Write-Host '注：程序使用系统 Evergreen WebView2 Runtime（Win11 / 新版 Win10 已自带）。'
Write-Host '    若双击后提示缺少组件，请安装 https://go.microsoft.com/fwlink/p/?LinkId=2124703'
