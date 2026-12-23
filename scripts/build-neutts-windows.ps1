<#
.SYNOPSIS
Builds NeuTTS Mini 1 native runtime (neutts.dll + neutts-data) for Windows x64 (AVX2+FMA+F16C)
with telemetry hard-disabled at compile time, and packages dist/neutts-native-2.0.0-windows-x64.tar.gz.

Requires: Visual Studio 2022 with "C++ Clang Compiler for Windows" (ClangCL), CMake 3.20+, Git.
#>
$ErrorActionPreference = "Stop"

$Root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$NeuttsCommit = "4041ce56190932e061ba9103e3175ddc9f29e868"
$Version = "2.0.0"

$Work = Join-Path ([System.IO.Path]::GetTempPath()) ("yuyue-neutts-" + [System.Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $Work | Out-Null

try {
    $Src = Join-Path $Work "neutts"
    Write-Host "▸ Cloning neuphonic/neutts @ $NeuttsCommit"
    git clone --recurse-submodules https://github.com/neuphonic/neutts.git $Src
    Push-Location $Src
    git checkout --quiet $NeuttsCommit
    git submodule update --init --recursive --quiet
    Pop-Location

    $Runtime = Join-Path $Src "runtime"
    $BuildDir = Join-Path $Work "build"
    Write-Host "▸ Configuring CMake (ClangCL, NEUTTS_SHARED=ON, telemetry disabled)"
    cmake -S $Runtime -B $BuildDir -T ClangCL `
        -DCMAKE_BUILD_TYPE=Release `
        -DNEUTTS_SHARED=ON `
        -DNEUTTS_CLI=OFF `
        -DNEUTTS_TESTS=OFF `
        -DNEUTTS_OFFICIAL_BUILD=OFF `
        -DNEUTTS_TELEMETRY_DEFAULT=-1 `
        -DNEUTTS_TELEMETRY_URL=""

    Write-Host "▸ Building neutts.dll"
    cmake --build $BuildDir --config Release --parallel

    $Stage = Join-Path $Work "neutts-native-windows-x64"
    New-Item -ItemType Directory -Path $Stage | Out-Null

    $Dll = Get-ChildItem -Path $BuildDir -Recurse -Filter "neutts.dll" | Select-Object -First 1
    if (-not $Dll) { throw "neutts.dll not found under $BuildDir" }
    Copy-Item $Dll.FullName (Join-Path $Stage "neutts.dll")

    $DataDir = Get-ChildItem -Path $BuildDir -Recurse -Directory -Filter "neutts-data" | Select-Object -First 1
    if (-not $DataDir) { throw "neutts-data folder not found under $BuildDir" }
    Copy-Item -Recurse $DataDir.FullName (Join-Path $Stage "neutts-data")
    Copy-Item (Join-Path $Src "LICENSE") (Join-Path $Stage "LICENSE")

    $OutDir = Join-Path $Root "dist"
    New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
    $Archive = Join-Path $OutDir "neutts-native-$Version-windows-x64.tar.gz"
    if (Test-Path $Archive) { Remove-Item $Archive }
    tar -C $Work -czf $Archive "neutts-native-windows-x64"

    $Hash = (Get-FileHash -Algorithm SHA256 $Archive).Hash.ToLowerInvariant()
    Write-Host "$Hash  $Archive"
    Write-Host "✓ Built $Archive"
}
finally {
    if (Test-Path $Work) { Remove-Item -Recurse -Force $Work }
}
