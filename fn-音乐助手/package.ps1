# 一键打包飞牛 .fpk（在项目根目录运行：.\package.ps1）
$ErrorActionPreference = "Stop"

$Root = $PSScriptRoot
$Source = Join-Path $Root "源代码"
$PkgDir = Join-Path $Root "飞牛应用"
$Parent = Split-Path $Root -Parent
$Tmp = Join-Path $Parent ".buildtmp-music-toolkit"
$Fnpack = Join-Path $Parent "fnpack.exe"

if (-not (Test-Path $Fnpack)) {
    Write-Error "未找到 fnpack.exe：$Fnpack"
    exit 1
}

# 1. 编译最新的 Linux AMD64 二进制（无 CGo 纯静态）
Write-Host "==> 编译 Go 二进制"
Push-Location $Source
$env:CGO_ENABLED = "0"; $env:GOOS = "linux"; $env:GOARCH = "amd64"
go build -ldflags="-s -w" -o music-toolkit-linux-amd64 .
Pop-Location

# 2. 复制二进制到 飞牛应用/app/
Write-Host "==> 复制二进制到 飞牛应用/app/"
Copy-Item (Join-Path $Source "music-toolkit-linux-amd64") (Join-Path $PkgDir "app\music-toolkit-linux-amd64") -Force

# 3. 在 飞牛应用 目录内调用 fnpack 打包（临时目录放在源目录之外，避免递归）
Write-Host "==> fnpack 打包"
if (Test-Path $Tmp) { Remove-Item $Tmp -Recurse -Force }
New-Item -ItemType Directory -Path $Tmp -Force | Out-Null
$env:TEMP = $Tmp; $env:TMP = $Tmp
Push-Location $PkgDir
& $Fnpack build
$code = $LASTEXITCODE
Pop-Location

# 4. 清理临时产物
Remove-Item (Join-Path $Source "music-toolkit-linux-amd64") -Force -ErrorAction SilentlyContinue
Remove-Item (Join-Path $PkgDir "app\music-toolkit-linux-amd64") -Force -ErrorAction SilentlyContinue
Remove-Item $Tmp -Recurse -Force -ErrorAction SilentlyContinue

if ($code -eq 0) {
    Write-Host "打包完成：$(Join-Path $PkgDir 'music-toolkit.fpk')"
}
exit $code
