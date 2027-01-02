#!/usr/bin/env pwsh
<#
.SYNOPSIS
Builds a self-contained Release portable ZIP (and optional Inno Setup installer)
for Yuyue on Windows (x64 or arm64), verifies all required runtime assets,
and writes SHA256SUMS-windows-<arch>.txt + windows-update-<arch>.json.

.EXAMPLE
  .\windows\package-release.ps1
  .\windows\package-release.ps1 -Arch x64 -Version 0.1.0 -BuildNumber 1 -BuildInstaller
#>
param(
    [ValidateSet("x64", "arm64")]
    [string]$Arch = "x64",
    [string]$Version = "",
    [int]$BuildNumber = 0,
    [switch]$SkipCoreBuild,
    [switch]$KeepAllLocales,
    [switch]$BuildInstaller,
    [string]$SignThumbprint = ""
)

$ErrorActionPreference = "Stop"
$Root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$WinDir = Join-Path $Root "windows"
$Proj = Join-Path $WinDir "Yuyue\Yuyue.csproj"
$Platform = if ($Arch -eq "arm64") { "ARM64" } else { "x64" }
$Rid = "win-$Arch"

[xml]$projXml = Get-Content $Proj
if ([string]::IsNullOrWhiteSpace($Version)) {
    $Version = ($projXml.Project.PropertyGroup.Version | Where-Object { $_ } | Select-Object -First 1)
    if ([string]::IsNullOrWhiteSpace($Version)) { $Version = "0.1.2" }
}
if ($BuildNumber -le 0) {
    $fileVer = ($projXml.Project.PropertyGroup.FileVersion | Where-Object { $_ } | Select-Object -First 1)
    if (-not [string]::IsNullOrWhiteSpace($fileVer)) {
        $parts = $fileVer.Split('.')
        if ($parts.Length -ge 4 -and ($parts[-1] -as [int]) -gt 0) {
            $BuildNumber = [int]$parts[-1]
        }
    }
    if ($BuildNumber -le 0) { $BuildNumber = 1 }
}
if ([string]::IsNullOrWhiteSpace($SignThumbprint) -and $env:YUYUE_SIGN_THUMBPRINT) {
    $SignThumbprint = $env:YUYUE_SIGN_THUMBPRINT
}

function Invoke-OptionalCodeSign([string]$targetFile) {
    if ([string]::IsNullOrWhiteSpace($SignThumbprint) -or -not (Test-Path $targetFile)) { return }
    $signtool = Get-Command "signtool.exe" -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -First 1
    if (-not $signtool) {
        $signtool = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\signtool.exe" -ErrorAction SilentlyContinue |
            Sort-Object FullName -Descending | Select-Object -ExpandProperty FullName -First 1
    }
    if (-not $signtool) {
        Write-Warning "signtool.exe not found; skipped Authenticode signing for $targetFile."
        return
    }
    Write-Host "      Signing $(Split-Path -Leaf $targetFile) with certificate $SignThumbprint..."
    & $signtool sign /sha1 $SignThumbprint /fd SHA256 /tr "http://timestamp.digicert.com" /td SHA256 $targetFile
    if ($LASTEXITCODE -ne 0) { throw "signtool.exe failed on $targetFile" }
}

function Resolve-VcCrtRedistDir([string]$TargetArch) {
    $candidates = [System.Collections.Generic.List[string]]::new()

    if (-not [string]::IsNullOrWhiteSpace($env:VCToolsRedistDir) -and (Test-Path $env:VCToolsRedistDir)) {
        $envArchDir = Join-Path $env:VCToolsRedistDir $TargetArch
        if (Test-Path $envArchDir) {
            foreach ($crtDir in (Get-ChildItem -Path $envArchDir -Directory -Filter "Microsoft.VC*.CRT" -ErrorAction SilentlyContinue | Sort-Object Name -Descending)) {
                $candidates.Add($crtDir.FullName)
            }
        }
    }

    $vsRoots = [System.Collections.Generic.List[string]]::new()
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (Test-Path $vswhere) {
        foreach ($line in (& $vswhere -all -products * -property installationPath 2>$null)) {
            $trimmed = "$line".Trim()
            if (-not [string]::IsNullOrWhiteSpace($trimmed) -and (Test-Path $trimmed) -and ($vsRoots -notcontains $trimmed)) {
                $vsRoots.Add($trimmed)
            }
        }
    }
    foreach ($progRoot in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if ([string]::IsNullOrWhiteSpace($progRoot)) { continue }
        $vsBase = Join-Path $progRoot "Microsoft Visual Studio"
        if (-not (Test-Path $vsBase)) { continue }
        foreach ($yearDir in (Get-ChildItem -Path $vsBase -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending)) {
            foreach ($editionDir in (Get-ChildItem -Path $yearDir.FullName -Directory -ErrorAction SilentlyContinue)) {
                if ($vsRoots -notcontains $editionDir.FullName) { $vsRoots.Add($editionDir.FullName) }
            }
        }
    }

    foreach ($vsRoot in $vsRoots) {
        $redistRoot = Join-Path $vsRoot "VC\Redist\MSVC"
        if (-not (Test-Path $redistRoot)) { continue }
        $allVerDirs = @(Get-ChildItem -Path $redistRoot -Directory -ErrorAction SilentlyContinue)
        $numericVerDirs = @($allVerDirs | Where-Object { $_.Name -match '^\d+\.\d+(\.\d+)*$' } | Sort-Object { try { [version]$_.Name } catch { [version]"0.0" } } -Descending)
        $otherVerDirs = @($allVerDirs | Where-Object { $_.Name -notmatch '^\d+\.\d+(\.\d+)*$' } | Sort-Object Name -Descending)
        foreach ($verDir in ($numericVerDirs + $otherVerDirs)) {
            $archDir = Join-Path $verDir.FullName $TargetArch
            if (-not (Test-Path $archDir)) { continue }
            foreach ($crtDir in (Get-ChildItem -Path $archDir -Directory -Filter "Microsoft.VC*.CRT" -ErrorAction SilentlyContinue | Sort-Object Name -Descending)) {
                if ($candidates -notcontains $crtDir.FullName) { $candidates.Add($crtDir.FullName) }
            }
        }
    }

    foreach ($dir in $candidates) {
        if ((Test-Path (Join-Path $dir "vcruntime140.dll")) -and (Test-Path (Join-Path $dir "msvcp140.dll"))) {
            return $dir
        }
    }

    # Local fallback when packaging x64 on a machine with VC++ Redistributable installed in System32
    if ($TargetArch -eq "x64" -and [System.Environment]::Is64BitOperatingSystem) {
        $sys32 = Join-Path $env:SystemRoot "System32"
        if ((Test-Path (Join-Path $sys32 "vcruntime140.dll")) -and (Test-Path (Join-Path $sys32 "msvcp140.dll"))) {
            return $sys32
        }
    }

    return $null
}

if (-not $SkipCoreBuild) {
    Write-Host "[1/6] Building Rust core + reader bundle ($Arch Release)..."
    & (Join-Path $WinDir "build-core.ps1") -Arch $Arch -SkipTokens
    if ($LASTEXITCODE -ne 0) { throw "build-core.ps1 failed" }
}

Write-Host "[2/6] Building & auditing English L10n dictionary..."
node (Join-Path $WinDir "build-l10n.mjs") --audit
if ($LASTEXITCODE -ne 0) { throw "windows/build-l10n.mjs --audit failed" }

$DistRoot = Join-Path $WinDir "dist"
$StageName = "Yuyue-$Version-windows-$Arch"
$StageDir = Join-Path $DistRoot $StageName
$ZipName = "$StageName.zip"
$ZipPath = Join-Path $DistRoot $ZipName

if (Test-Path $StageDir) { Remove-Item -Recurse -Force $StageDir }
if (Test-Path $ZipPath) { Remove-Item -Force $ZipPath }
New-Item -ItemType Directory -Force -Path $DistRoot | Out-Null

Write-Host "[3/6] Publishing self-contained WinUI 3 app ($Rid v$Version build $BuildNumber)..."
$publishArgs = @(
    "publish", $Proj,
    "-c", "Release",
    "-p:Platform=$Platform",
    "-r", $Rid,
    "--self-contained", "true",
    "-p:WindowsAppSDKSelfContained=true",
    "-p:PublishSingleFile=false",
    "-p:Version=$Version",
    "-p:AssemblyVersion=$Version.$BuildNumber",
    "-p:FileVersion=$Version.$BuildNumber",
    "-o", $StageDir
)

& dotnet @publishArgs
if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed" }

# Strip debug symbols from release distribution
Get-ChildItem $StageDir -Filter "*.pdb" -Recurse | Remove-Item -Force -ErrorAction SilentlyContinue

# Trim ~80 unused WindowsAppSDK satellite locale folders (keeps zh/en only, saving ~25-35 MB)
if (-not $KeepAllLocales) {
    $keepLocales = @("zh-CN", "zh-TW", "zh-Hans", "zh-Hant", "en-US", "en-GB", "en")
    $localeRegex = '^[a-z]{2,3}(-[A-Za-z0-9]{2,8}){1,2}$'
    $removed = 0
    Get-ChildItem $StageDir -Directory | Where-Object {
        $_.Name -match $localeRegex -and ($keepLocales -notcontains $_.Name)
    } | ForEach-Object {
        Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
        $removed++
    }
    Write-Host "      Trimmed $removed unused satellite locale folders (kept zh/en)."
}

# Bundle MSVC C/C++ runtime DLLs app-locally beside Yuyue.exe so clean Windows 10/11
# machines without Visual C++ 2015-2022 Redistributable can load yuyue_core.dll,
# onnxruntime.dll, and transcribe/ggml DLLs cleanly (both Setup and portable ZIP).
$vcCrtDir = Resolve-VcCrtRedistDir $Arch
if (-not $vcCrtDir) {
    throw "Could not locate MSVC CRT redistributable DLLs (vcruntime140.dll / msvcp140.dll) for $Arch. Install Visual Studio C++ Redistributable tools."
}
$vcRequiredDlls = if ($Arch -eq "x64") {
    @("vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll", "msvcp140_1.dll")
} else {
    @("vcruntime140.dll", "msvcp140.dll", "msvcp140_1.dll")
}
$vcOptionalDlls = @("vcruntime140_1.dll", "msvcp140_2.dll", "msvcp140_atomic_wait.dll", "concrt140.dll")
$copiedVcDlls = [System.Collections.Generic.List[string]]::new()
foreach ($dll in $vcRequiredDlls) {
    $src = Join-Path $vcCrtDir $dll
    if (-not (Test-Path $src)) {
        throw "Required MSVC CRT redistributable DLL '$dll' not found in '$vcCrtDir'."
    }
    Copy-Item $src (Join-Path $StageDir $dll) -Force
    $copiedVcDlls.Add($dll)
}
foreach ($dll in $vcOptionalDlls) {
    if ($copiedVcDlls -contains $dll) { continue }
    $src = Join-Path $vcCrtDir $dll
    if (Test-Path $src) {
        Copy-Item $src (Join-Path $StageDir $dll) -Force
        $copiedVcDlls.Add($dll)
    }
}
Write-Host "      Bundled MSVC CRT DLLs from $vcCrtDir : $($copiedVcDlls -join ', ')"

Write-Host "[4/6] Verifying required release manifest files..."
$requiredFiles = @(
    "Yuyue.exe",
    "yuyue_core.dll",
    "vcruntime140.dll",
    "msvcp140.dll",
    "msvcp140_1.dll",
    "onnxruntime.dll",
    "WebView2Loader.dll",
    "Assets\AppIcon.ico",
    "Assets\FileIcons\book-epub.ico",
    "Assets\FileIcons\book-pdf.ico",
    "Assets\FileIcons\book-mobi.ico",
    "Assets\FileIcons\book-txt.ico",
    "Assets\FileIcons\book-md.ico",
    "Assets\FileIcons\book-audio.ico",
    "Assets\FileIcons\book-yuyue.ico",
    "Assets\FileIcons\book-doc.ico",
    "Assets\Brands\obsidian.png",
    "Assets\Brands\deepseek.png",
    "Assets\Reader\reader.js",
    "Assets\Reader\reader.css",
    "Assets\Reader\caption.html",
    "Assets\Reader\caption.js",
    "Assets\Reader\caption.css",
    "Assets\L10n\en.json",
    "Assets\Dict\ecdict.tsv",
    "Assets\Shared\wifi-page.html",
    "Assets\Shared\book-opening.png",
    "Assets\Shared\changelog\zh-Hans.md",
    "Assets\Shared\changelog\zh-Hant.md",
    "Assets\Shared\changelog\en.md"
)
if ($Arch -eq "x64") {
    $requiredFiles += @(
        "vcruntime140_1.dll",
        "transcribe.dll",
        "ggml.dll",
        "ggml-base.dll",
        "neutts.dll",
        "neutts-data"
    )
}
$missing = @()
foreach ($rel in $requiredFiles) {
    $full = Join-Path $StageDir $rel
    if (-not (Test-Path $full)) { $missing += $rel }
}
if ($Arch -eq "x64" -and -not (Get-ChildItem -Path $StageDir -Filter "ggml-cpu*.dll" -ErrorAction SilentlyContinue)) {
    $missing += "ggml-cpu*.dll"
}
if ($missing.Count -gt 0) {
    throw "Release staging verification failed! Missing required files: $($missing -join ', ')"
}
Write-Host "      All $($requiredFiles.Count) required runtime assets verified."
Invoke-OptionalCodeSign (Join-Path $StageDir "Yuyue.exe")

Write-Host "[5/6] Compressing portable archive -> $ZipPath"
$PortableDataDir = Join-Path $StageDir "data"
New-Item -ItemType Directory -Force -Path $PortableDataDir | Out-Null
[System.IO.File]::WriteAllText(
    (Join-Path $PortableDataDir "README.txt"),
    "Yuyue Portable Data Directory`r`nKeeping this folder next to Yuyue.exe enables portable mode automatically.`r`nDelete this folder only if you want Yuyue to use %LocalAppData%\Yuyue instead.`r`n",
    [System.Text.UTF8Encoding]::new($false)
)
Compress-Archive -Path $StageDir -DestinationPath $ZipPath -CompressionLevel Optimal
# Remove portable marker before building Inno Setup installer (Program Files is read-only).
Remove-Item -Recurse -Force $PortableDataDir -ErrorAction SilentlyContinue
$zipSizeMb = [Math]::Round((Get-Item $ZipPath).Length / 1MB, 1)
Write-Host "      Portable ZIP ready: $ZipName ($zipSizeMb MB)"

$artifacts = @($ZipPath)

if ($BuildInstaller) {
    $issPath = Join-Path $WinDir "installer.iss"
    $iscc = Get-Command "ISCC.exe" -ErrorAction SilentlyContinue
    if (-not $iscc) {
        $candidates = @(
            "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
            "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
            "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
        )
        $found = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
        if ($found) { $iscc = Get-Item $found }
    }
    if (-not $iscc) {
        Write-Warning "Inno Setup 6 (ISCC.exe) not found; skipped installer build. Install Inno Setup 6 or run without -BuildInstaller."
    } else {
        $isccExe = if ($iscc -is [System.Management.Automation.CommandInfo]) { $iscc.Source } else { $iscc.FullName }
        Write-Host "      Building Windows Setup installer via Inno Setup ($issPath)..."
        & $isccExe "/DMyAppVersion=$Version" "/DMyBuildNumber=$BuildNumber" "/DMyArch=$Arch" "/DStageDir=$StageDir" "/DOutDir=$DistRoot" $issPath
        if ($LASTEXITCODE -ne 0) { throw "ISCC.exe failed" }
        $setupPath = Join-Path $DistRoot "$StageName-Setup.exe"
        if (Test-Path $setupPath) {
            Invoke-OptionalCodeSign $setupPath
            $setupMb = [Math]::Round((Get-Item $setupPath).Length / 1MB, 1)
            Write-Host "      Installer ready: $(Split-Path -Leaf $setupPath) ($setupMb MB)"
            $artifacts += $setupPath
        }
    }
}

Write-Host "[6/6] Computing SHA-256 checksums and update manifest fragment..."
$sumsPath = Join-Path $DistRoot "SHA256SUMS-windows-$Arch.txt"
$sumLines = @()
$primaryArtifact = $artifacts[-1]
$primaryHash = ""
foreach ($art in $artifacts) {
    $hash = (Get-FileHash -Algorithm SHA256 -Path $art).Hash.ToLowerInvariant()
    $leaf = Split-Path -Leaf $art
    $sumLines += "$hash  $leaf"
    if ($art -eq $primaryArtifact) { $primaryHash = $hash }
}
[System.IO.File]::WriteAllText($sumsPath, ($sumLines -join "`n") + "`n", [System.Text.UTF8Encoding]::new($false))

$primaryLeaf = Split-Path -Leaf $primaryArtifact
$updateFragment = [ordered]@{
    arch = $Arch
    version = $Version
    build = $BuildNumber
    file = $primaryLeaf
    url = "https://github.com/inokoru/yuyue/releases/download/v$Version/$primaryLeaf"
    sha256 = $primaryHash
    size = (Get-Item $primaryArtifact).Length
} | ConvertTo-Json -Depth 4
$fragPath = Join-Path $DistRoot "windows-update-$Arch.json"
[System.IO.File]::WriteAllText($fragPath, $updateFragment + "`n", [System.Text.UTF8Encoding]::new($false))

Write-Host "Done! Artifacts in $DistRoot :"
foreach ($line in $sumLines) { Write-Host "  $line" }
