#Requires -Version 5.1
<#
.SYNOPSIS
  Build Windows package (default Release), zip portable, and compile Inno Setup installer.

.PARAMETER Configuration
  Flutter build configuration: Release (default) or Debug.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts/pack_windows.ps1
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts/pack_windows.ps1 -Configuration Debug
#>
param(
  [ValidateSet('Release', 'Debug')]
  [string]$Configuration = 'Release'
)

$ErrorActionPreference = 'Stop'

$Root = Resolve-Path (Join-Path $PSScriptRoot '..')
Set-Location $Root

function Get-PubspecVersion {
  $line = Get-Content (Join-Path $Root 'pubspec.yaml') |
    Where-Object { $_ -match '^\s*version\s*:' } |
    Select-Object -First 1
  if (-not $line) { return '0.1.0+0' }
  # 保留小编号：0.2.0+3 -> 产物名 AIReelStudio-0.2.0+3-...
  return ($line -split ':', 2)[1].Trim()
}

function Find-InnoSetupCompiler {
  # 1) PATH / where.exe
  $fromPath = Get-Command 'ISCC.exe' -ErrorAction SilentlyContinue
  if ($fromPath -and (Test-Path $fromPath.Source)) {
    return $fromPath.Source
  }
  try {
    $whereOut = & where.exe ISCC.exe 2>$null
    if ($LASTEXITCODE -eq 0 -and $whereOut) {
      $first = ($whereOut | Select-Object -First 1).ToString().Trim()
      if ($first -and (Test-Path $first)) { return $first }
    }
  } catch {}

  # 2) Uninstall registry (InstallLocation)
  $uninstallRoots = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
  )
  foreach ($root in $uninstallRoots) {
    $apps = Get-ItemProperty $root -ErrorAction SilentlyContinue |
      Where-Object { $_.DisplayName -match '^\s*Inno Setup\b' }
    foreach ($app in $apps) {
      $loc = $app.InstallLocation
      if (-not $loc -and $app.UninstallString) {
        # UninstallString 形如 "D:\Program Files\Inno Setup 7\unins000.exe"
        $u = $app.UninstallString.Trim().Trim('"')
        if ($u) { $loc = Split-Path $u -Parent }
      }
      if (-not $loc) { continue }
      $candidate = Join-Path $loc 'ISCC.exe'
      if (Test-Path $candidate) { return (Resolve-Path $candidate).Path }
    }
  }

  # 3) 常见根目录下扫描 "Inno Setup *" 文件夹
  $searchRoots = @(
    ${env:ProgramFiles},
    ${env:ProgramFiles(x86)},
    (Join-Path $env:LOCALAPPDATA 'Programs'),
    'D:\Program Files',
    'D:\Program Files (x86)',
    'E:\Program Files',
    'E:\Program Files (x86)'
  ) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique

  $found = foreach ($base in $searchRoots) {
    Get-ChildItem -Path $base -Directory -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -match '^Inno Setup\b' } |
      ForEach-Object {
        $exe = Join-Path $_.FullName 'ISCC.exe'
        if (Test-Path $exe) { $exe }
      }
  }
  if ($found) {
    # 优先版本号更高的目录名（Inno Setup 7 > 6）
    $best = $found |
      Sort-Object {
        if ($_ -match 'Inno Setup\s+(\d+)') { [int]$Matches[1] } else { 0 }
      } -Descending |
      Select-Object -First 1
    return (Resolve-Path $best).Path
  }

  return $null
}

$Version = Get-PubspecVersion
$Dist = Join-Path $Root 'dist'
$BuildDir = Join-Path $Root "build\windows\x64\runner\$Configuration"
$ZipName = "AIReelStudio-$Version-windows-x64.zip"
$ZipPath = Join-Path $Dist $ZipName
$FlutterBuildFlag = if ($Configuration -eq 'Debug') { '--debug' } else { '--release' }

function Repair-FlutterConstFinder {
  # Flutter 3.47 起引擎 windows-x64-flutter.zip 不再带 const_finder，
  # 但工具链仍从 engine\windows-x64\ 读取；完整文件在 font-subset.zip。
  $cacheRoot = $null
  if ($env:FLUTTER_ROOT) {
    $cacheRoot = Join-Path $env:FLUTTER_ROOT 'bin\cache'
  } else {
    $flutterCmd = Get-Command flutter.bat, flutter -ErrorAction SilentlyContinue |
      Select-Object -First 1
    if ($flutterCmd -and $flutterCmd.Source) {
      # ...\flutter\bin\flutter.bat -> ...\flutter\bin\cache
      $binDir = Split-Path -Parent $flutterCmd.Source
      $cacheRoot = Join-Path $binDir 'cache'
    }
  }
  if (-not $cacheRoot -or -not (Test-Path $cacheRoot)) {
    foreach ($candidate in @(
      'D:\Program Files\flutter\bin\cache',
      'C:\flutter\bin\cache',
      (Join-Path $env:LOCALAPPDATA 'flutter\bin\cache')
    )) {
      if (Test-Path $candidate) { $cacheRoot = $candidate; break }
    }
  }
  if (-not $cacheRoot -or -not (Test-Path $cacheRoot)) { return }

  $engineDir = Join-Path $cacheRoot 'artifacts\engine\windows-x64'
  $constFinder = Join-Path $engineDir 'const_finder.dart.snapshot'
  if (Test-Path $constFinder) { return }

  $stamp = Get-Content (Join-Path $cacheRoot 'engine.stamp') -ErrorAction SilentlyContinue
  if (-not $stamp) { return }
  $stamp = $stamp.Trim()
  $baseUrl = if ($env:FLUTTER_STORAGE_BASE_URL) {
    $env:FLUTTER_STORAGE_BASE_URL.TrimEnd('/')
  } else {
    'https://storage.googleapis.com'
  }
  $url = "$baseUrl/flutter_infra_release/flutter/$stamp/windows-x64/font-subset.zip"
  $tmp = Join-Path $env:TEMP "flutter-font-subset-$stamp"
  New-Item -ItemType Directory -Force -Path $tmp | Out-Null
  $zip = Join-Path $tmp 'font-subset.zip'
  Write-Host "==> Restoring missing const_finder from font-subset.zip" -ForegroundColor Yellow
  Write-Host "    $url"
  & curl.exe -L -k --fail --retry 3 -o $zip $url
  if ($LASTEXITCODE -ne 0) {
    throw "Failed to download font-subset.zip (needed for const_finder). $url"
  }
  $extract = Join-Path $tmp 'extract'
  if (Test-Path $extract) { Remove-Item -Recurse -Force $extract }
  Expand-Archive -Path $zip -DestinationPath $extract -Force
  $found = Get-ChildItem $extract -Recurse -Filter 'const_finder.dart.snapshot' |
    Select-Object -First 1
  if (-not $found) {
    throw 'font-subset.zip downloaded but const_finder.dart.snapshot not found inside'
  }
  New-Item -ItemType Directory -Force -Path $engineDir | Out-Null
  Copy-Item -Force $found.FullName $constFinder
  $fontSubsetExe = Get-ChildItem $extract -Recurse -Filter 'font-subset.exe' |
    Select-Object -First 1
  if ($fontSubsetExe) {
    Copy-Item -Force $fontSubsetExe.FullName (Join-Path $engineDir 'font-subset.exe')
  }
  Write-Host "    Restored: $constFinder" -ForegroundColor Green
}

if ($Configuration -eq 'Release') {
  Repair-FlutterConstFinder
}

Write-Host "==> Flutter pub get" -ForegroundColor Cyan
flutter pub get
if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed" }

# OpenCV（opencv.full）：缺本地包则自动镜像拉取（已有则跳过）
$EnsureOpenCv = Join-Path $PSScriptRoot 'fetch_opencv_full.ps1'
Write-Host "==> Ensure OpenCV local bundle" -ForegroundColor Cyan
& powershell -ExecutionPolicy Bypass -File $EnsureOpenCv
if ($LASTEXITCODE -ne 0) { throw "fetch_opencv_full.ps1 failed" }
$OpenCvEnv = Join-Path $Root 'tools\opencv-full\env.ps1'
if (-not (Test-Path $OpenCvEnv)) { throw "missing $OpenCvEnv after fetch" }
. $OpenCvEnv
Write-Host "==> OpenCV_DIR=$env:OpenCV_DIR" -ForegroundColor Cyan

$PatchDartCv = Join-Path $PSScriptRoot 'patch_dartcv_local_opencv.ps1'
Write-Host "==> Patch dartcv4 to use local OpenCV (no source build)" -ForegroundColor Cyan
& powershell -ExecutionPolicy Bypass -File $PatchDartCv
if ($LASTEXITCODE -ne 0) { throw "patch_dartcv_local_opencv.ps1 failed" }

Write-Host "==> flutter build windows $FlutterBuildFlag (v$Version, $Configuration)" -ForegroundColor Cyan
flutter build windows $FlutterBuildFlag
if ($LASTEXITCODE -ne 0) { throw "flutter build windows failed" }

if (-not (Test-Path (Join-Path $BuildDir 'ai_reel_studio.exe'))) {
  throw "App exe not found: $BuildDir"
}
# Catch CMAKE_INSTALL_PREFIX pointing at the wrong config (hollow Release = exe only).
$AppSo = Join-Path $BuildDir 'data\app.so'
$FlutterDll = Join-Path $BuildDir 'flutter_windows.dll'
if (-not (Test-Path $FlutterDll)) {
  throw "Incomplete bundle (missing flutter_windows.dll). CMAKE_INSTALL_PREFIX likely wrong: $BuildDir"
}
if ($Configuration -eq 'Release' -and -not (Test-Path $AppSo)) {
  throw "Incomplete Release bundle (missing data\app.so). Check CMAKE_INSTALL_PREFIX vs $BuildDir"
}

New-Item -ItemType Directory -Force -Path $Dist | Out-Null

if (Test-Path $ZipPath) { Remove-Item -Force $ZipPath }

Write-Host "==> Zip portable package -> $ZipPath" -ForegroundColor Cyan
# Compress-Archive needs a folder name inside zip; stage a clean copy
$Stage = Join-Path $Dist "AIReelStudio-$Version"
if (Test-Path $Stage) { Remove-Item -Recurse -Force $Stage }
New-Item -ItemType Directory -Force -Path $Stage | Out-Null
Copy-Item -Path (Join-Path $BuildDir '*') -Destination $Stage -Recurse -Force
Compress-Archive -Path $Stage -DestinationPath $ZipPath -Force
Remove-Item -Recurse -Force $Stage

$Iscc = Find-InnoSetupCompiler
if (-not $Iscc) {
  throw @"
Inno Setup compiler (ISCC.exe) not found.
Install Inno Setup from https://jrsoftware.org/isinfo.php then re-run.
Looked in: PATH, uninstall registry, and common Program Files folders.
"@
}

Write-Host "==> Inno Setup: $Iscc" -ForegroundColor Cyan
Write-Host "==> Source: $BuildDir" -ForegroundColor Cyan
$Iss = Join-Path $Root 'installer\windows\ai_reel_studio.iss'
& $Iscc `
  "/DMyAppVersion=$Version" `
  "/DMyReleaseDir=$BuildDir" `
  "/DMyOutputDir=$Dist" `
  $Iss
if ($LASTEXITCODE -ne 0) { throw "ISCC failed" }

Write-Host ""
Write-Host "Done." -ForegroundColor Green
Write-Host "  Portable: $ZipPath"
Write-Host "  Setup:    $(Join-Path $Dist "AIReelStudio-$Version-Setup.exe")"
