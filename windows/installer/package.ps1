$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Find-InnoCompiler {
    $command = Get-Command ISCC.exe -CommandType Application -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }

    foreach ($version in 7, 6) {
        foreach ($root in @("$env:LOCALAPPDATA\Programs", $env:ProgramFiles, ${env:ProgramFiles(x86)})) {
            if (-not $root) { continue }
            $candidate = Join-Path $root "Inno Setup $version\ISCC.exe"
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
        }
    }

    throw 'Install Inno Setup 6.7 or newer and make ISCC.exe available on PATH.'
}

function Get-ReleaseCrt {
    param([string]$BuildDirectory)

    $cache = Join-Path $BuildDirectory 'CMakeCache.txt'
    $instance = Select-String -LiteralPath $cache -Pattern '^CMAKE_GENERATOR_INSTANCE:INTERNAL=([^,]+)' |
        Select-Object -First 1
    if (-not $instance) { throw "Visual Studio instance not found in $cache." }

    $vc = Join-Path $instance.Matches[0].Groups[1].Value 'VC'
    $versionFile = Join-Path $vc 'Auxiliary\Build\Microsoft.VCRedistVersion.default.txt'
    if (-not (Test-Path -LiteralPath $versionFile -PathType Leaf)) {
        throw "MSVC redistributable metadata not found: $versionFile. Check the Visual Studio C++ workload."
    }
    $version = (Get-Content -LiteralPath $versionFile -Raw).Trim()
    if ($version -notmatch '^\d+\.\d+\.\d+$') { throw "Invalid MSVC redistributable version in $versionFile." }

    $redist = Join-Path $vc "Redist\MSVC\$version\x64"
    if (-not (Test-Path -LiteralPath $redist -PathType Container)) {
        throw "x64 MSVC redistributable directory not found: $redist."
    }
    $crt = @(Get-ChildItem -LiteralPath $redist -Directory | Where-Object Name -Match '^Microsoft\.VC\d+\.CRT$')
    if ($crt.Count -ne 1) { throw "Expected one x64 MSVC CRT directory under $redist." }
    foreach ($dll in 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') {
        if (-not (Test-Path -LiteralPath (Join-Path $crt[0].FullName $dll) -PathType Leaf)) {
            throw "MSVC redistributable file missing: $dll in $($crt[0].FullName)."
        }
    }
    Get-ChildItem -LiteralPath $crt[0].FullName -File -Filter '*.dll'
}

if ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64') {
    throw 'Build this installer on an x64 Windows host.'
}
$buildArgs = @('build', 'windows', '--release')
$buildCommand = Get-Command fvm -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if ($buildCommand) {
    $buildArgs = @('flutter') + $buildArgs
} else {
    $buildCommand = Get-Command flutter -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $buildCommand) { throw 'Neither FVM nor Flutter was found on PATH. Add Flutter to PATH, or install FVM and run fvm install.' }
}
$iscc = Find-InnoCompiler
$project = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
$build = Join-Path $project 'build\windows\x64'
$release = Join-Path $build 'runner\Release'
$output = Join-Path $project 'build\windows\installer'
$runner = 'firmware_tool.exe'

Push-Location -LiteralPath $project
try {
    & $buildCommand.Source @buildArgs
    if ($LASTEXITCODE -ne 0) { throw "Flutter Windows Release build failed (exit $LASTEXITCODE)." }
} finally {
    Pop-Location
}

$manifest = Join-Path $build 'install_manifest.txt'
if (-not (Test-Path -LiteralPath $manifest -PathType Leaf)) { throw "CMake install manifest missing: $manifest." }
$releasePrefix = "$release\"
# CMake may omit executables that are already at their destination.
$bundleFiles = @(
    $runner
    'firmware_update_launcher.exe'
    foreach ($entry in Get-Content -LiteralPath $manifest -Encoding UTF8) {
        if (-not $entry) { continue }
        $file = [IO.Path]::GetFullPath($entry)
        if (-not $file.StartsWith($releasePrefix, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Unexpected file outside the x64 Release directory in ${manifest}: $file."
        }
        if ([IO.Path]::GetExtension($file) -notin '.pdb', '.lib', '.exp') {
            $file.Substring($releasePrefix.Length)
        }
    }
) | Select-Object -Unique

foreach ($required in 'flutter_windows.dll', 'data\icudtl.dat', 'data\app.so', 'data\flutter_assets\AssetManifest.bin') {
    if ($required -notin $bundleFiles) { throw "Required Release file not listed in ${manifest}: $required." }
}
foreach ($relative in $bundleFiles) {
    $file = Get-Item -LiteralPath (Join-Path $release $relative) -ErrorAction SilentlyContinue
    if (-not $file -or $file.PSIsContainer) {
        throw "Missing Release file: $relative. Build directory: $release."
    }
}

$version = (Get-Item -LiteralPath (Join-Path $release $runner)).VersionInfo
if ($version.FileVersion -notmatch '^(?<release>(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*))(?:\+[0-9]+)?$') {
    throw "Invalid application version in $($runner): '$($version.FileVersion)'."
}
$releaseVersion = $Matches.release
$numericVersion = "$($version.FileMajorPart).$($version.FileMinorPart).$($version.FileBuildPart).$($version.FilePrivatePart)"
$installerName = "FirmwareTool-$releaseVersion-windows-x64-Setup"
$crtFiles = @(Get-ReleaseCrt $build)

$staging = Join-Path $output ('.package-' + [Guid]::NewGuid().ToString('N'))
$payload = Join-Path $staging 'app'
New-Item -ItemType Directory -Path $staging -Force | Out-Null
try {
    foreach ($relative in $bundleFiles) {
        $destination = Join-Path $payload $relative
        New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $release $relative) -Destination $destination
    }
    foreach ($dll in $crtFiles) {
        if (Test-Path -LiteralPath (Join-Path $payload $dll.Name)) {
            throw "Release bundle already contains an MSVC DLL: $($dll.Name)."
        }
        Copy-Item -LiteralPath $dll.FullName -Destination $payload
    }

    & $iscc "/DAppVersion=$releaseVersion" "/DNumericVersion=$numericVersion" `
        "/DPayloadDir=$payload" "/DOutputDirectory=$staging" "/DInstallerName=$installerName" `
        (Join-Path $PSScriptRoot 'firmware_tool.iss')
    if ($LASTEXITCODE -ne 0) { throw "Inno Setup compilation failed (exit $LASTEXITCODE)." }

    $compiled = Join-Path $staging "$installerName.exe"
    if (-not (Test-Path -LiteralPath $compiled -PathType Leaf) -or (Get-Item -LiteralPath $compiled).Length -eq 0) {
        throw "Inno Setup did not produce the expected installer: $compiled."
    }
    $installer = Join-Path $output "$installerName.exe"
    Move-Item -LiteralPath $compiled -Destination $installer -Force
} finally {
    Remove-Item -LiteralPath $staging -Recurse -Force
}
Write-Output "Installer: $installer"
