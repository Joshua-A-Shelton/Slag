# Builds Slag's tests and samples for Windows on ARM64 on an x64 PC, and packs
# them into one zip to run there: no ARM64 machine is at hand all the time
# (ADR 0070). Unzip it on the ARM64 machine and double-click run-tests.cmd.
#
#   powershell -ExecutionPolicy Bypass -File tools\make-windows-arm64-tests.ps1
#
# Needs: Visual Studio's "MSVC v143 C++ ARM64/ARM64EC build tools", and CMake,
# Ninja, Git and Slang (with DXC) on PATH. D3D12 only. The zip is written to
# build\.

$ErrorActionPreference = 'Stop'

function Fail([string]$message) {
    Write-Host ''
    Write-Host "error: $message" -ForegroundColor Red
    exit 1
}

$repo = Split-Path -Parent $PSScriptRoot
Set-Location $repo
foreach ($tool in 'cmake', 'ninja', 'git', 'slangc') {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { Fail "$tool isn't on PATH" }
}
if (git status --porcelain --untracked-files=no) { Fail 'the Slag folder has local changes; commit or undo them first' }
$commit = git rev-parse --short HEAD

$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
if (-not (Test-Path $vswhere)) { Fail "Visual Studio isn't installed" }
$vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.ARM64 -property installationPath
if (-not $vs) { Fail "Visual Studio's ARM64 C++ build tools aren't installed" }
cmd /c "`"$vs\VC\Auxiliary\Build\vcvarsamd64_arm64.bat`" >nul && set" | ForEach-Object {
    if ($_ -match '^([^=]+)=(.*)$') { Set-Item -Path "env:$($matches[1])" -Value $matches[2] }
}

$name = "slag-windows-arm64-tests-$(Get-Date -Format yyyy-MM-dd)-$commit"
$stage = "$repo\build\windows-arm64\$name"
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }

foreach ($preset in 'debug', 'release') {
    Write-Host "==> Building $preset"
    $build = "$repo\build\windows-arm64\$preset"
    # The static C++ runtime, so nothing has to be installed there.
    cmake --preset $preset -B $build -DCMAKE_SYSTEM_NAME=Windows -DCMAKE_SYSTEM_PROCESSOR=ARM64 `
        '-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded$<$<CONFIG:Debug>:Debug>' `
        -DSLAG_BACKEND_VULKAN=OFF -DSLAG_PORTABLE_TESTS=ON
    if ($LASTEXITCODE -ne 0) { Fail "configuring $preset failed" }
    cmake --build $build
    if ($LASTEXITCODE -ne 0) { Fail "building $preset failed" }

    $folders = [ordered]@{ 'tests\unit' = 'unit'; 'tests\validation' = 'validation'; 'tests\backend' = 'backend'; 'samples' = 'samples' }
    foreach ($from in $folders.Keys) {
        $to = "$stage\$preset\$($folders[$from])"
        New-Item -ItemType Directory -Force $to | Out-Null
        Copy-Item "$build\$from\*.exe" $to
        foreach ($folder in 'D3D12', 'shaders') {
            if (Test-Path "$build\$from\$folder") { Copy-Item -Recurse "$build\$from\$folder" $to }
        }
    }
    Remove-Item "$stage\$preset\samples\crash.exe" # loses the device on purpose
    New-Item -ItemType Directory "$stage\$preset\backend\golden" | Out-Null
    Copy-Item "$repo\tests\golden\*.rgba" "$stage\$preset\backend\golden" -Exclude '*.actual.rgba'
}

Copy-Item "$repo\tools\windows-arm64-run-tests.ps1" $stage
Set-Content -Encoding ascii "$stage\run-tests.cmd" @'
@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0windows-arm64-run-tests.ps1"
pause
'@
Set-Content -Encoding ascii "$stage\commit.txt" $commit

$zip = "$repo\build\$name.zip"
if (Test-Path $zip) { Remove-Item $zip }
Compress-Archive -Path $stage -DestinationPath $zip
Write-Host ''
Write-Host "Done: $zip"
