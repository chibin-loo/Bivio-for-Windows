# Builds pdf2tex.exe (the PDF to LaTeX tool) for Windows and puts it, with the libraries it needs, in
# windows/src-tauri/pdf2tex, where the installer takes it from. Does nothing when it is already there.
#
#   pwsh Reconstruct/build-windows.ps1 [-Tests] [-Force]
#
# -Tests also builds build/reconstruct/pdf2tex-tests.exe. Needs Visual Studio's C++ tools. PDFium,
# miniz and, when no swiftc is on PATH, Swift itself are downloaded: PDFium and miniz are checked
# against pinned SHA-256 digests (Vendor/*/UPSTREAM.md), Swift's installer against its signature.
param([switch]$Tests, [switch]$Force)
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$SwiftVersion = "6.4.4"
$repo = Split-Path -Parent $PSScriptRoot
$out = Join-Path $repo "windows\src-tauri\pdf2tex"
$work = Join-Path $repo "build\reconstruct"
$vendor = Join-Path $repo "build\vendor"
if ((Test-Path "$out\pdf2tex.exe") -and -not $Force -and -not $Tests) { Write-Host "pdf2tex is already built: $out"; exit 0 }
New-Item -ItemType Directory -Force $work, $vendor | Out-Null

function Get-Pinned([string]$Url, [string]$Sha256, [string]$Folder) {
    if (Test-Path "$Folder\.complete") { return }
    $file = "$Folder.download"
    Invoke-WebRequest $Url -OutFile $file
    $actual = (Get-FileHash -Algorithm SHA256 $file).Hash.ToLower()
    if ($actual -ne $Sha256) { Remove-Item $file; throw "$Url doesn't match its pinned SHA-256 (it is $actual); not using it." }
    New-Item -ItemType Directory -Force $Folder | Out-Null
    & "$env:SystemRoot\System32\tar.exe" -xf $file -C $Folder
    if ($LASTEXITCODE -ne 0) { throw "Couldn't unpack $Url" }
    Remove-Item $file
    New-Item -ItemType File "$Folder\.complete" | Out-Null
}
$pdfium = Join-Path $vendor "pdfium-8193-win-x64"
$miniz = Join-Path $vendor "miniz-3.1.2"
Get-Pinned "https://github.com/bblanchon/pdfium-binaries/releases/download/chromium/8193/pdfium-win-x64.tgz" "7af887b8d1644395b5b2f536c67e58c8901e6cd5d3ae78b6d1aa94e6cb92017f" $pdfium
Get-Pinned "https://github.com/richgel999/miniz/releases/download/3.1.2/miniz-3.1.2.zip" "f0446d863f9c19926ad9483c523fdc42e42b8d4a6a431d27e09d49c79a140d9a" $miniz
Copy-Item "$pdfium\lib\pdfium.dll.lib" "$pdfium\lib\pdfium.lib"

# Swift, from swift.org. Its installer sets PATH and SDKROOT for programs started later, not for this one.
function Update-Environment {
    $env:Path = (@([Environment]::GetEnvironmentVariable("Path", "Machine"), [Environment]::GetEnvironmentVariable("Path", "User"), $env:Path) | Where-Object { $_ }) -join ";"
    foreach ($scope in "Machine", "User") { $s = [Environment]::GetEnvironmentVariable("SDKROOT", $scope); if ($s) { $env:SDKROOT = $s } }
}
if (-not (Get-Command swiftc -ErrorAction SilentlyContinue)) { Update-Environment }
if (-not (Get-Command swiftc -ErrorAction SilentlyContinue)) {
    $installer = Join-Path ([IO.Path]::GetTempPath()) "swift-$SwiftVersion.exe"
    Write-Host "Downloading Swift $SwiftVersion"
    & "$env:SystemRoot\System32\curl.exe" --proto "=https" --proto-redir "=https" -fsSL --retry 3 -o $installer "https://download.swift.org/swift-$SwiftVersion-release/windows10/swift-$SwiftVersion-RELEASE/swift-$SwiftVersion-RELEASE-windows10.exe"
    if ($LASTEXITCODE -ne 0) { throw "Couldn't download Swift" }
    $signature = Get-AuthenticodeSignature $installer
    Write-Host "Signed by: $($signature.SignerCertificate.Subject)"
    if ($signature.Status -ne "Valid") { throw "The Swift installer's signature isn't valid ($($signature.Status)); not running it." }
    $p = Start-Process $installer -ArgumentList "/quiet", "/norestart" -Wait -PassThru
    if ($p.ExitCode -notin 0, 3010) { throw "Swift's installer ended with code $($p.ExitCode)" }
    Remove-Item $installer
    Update-Environment
}
& swiftc --version
if ($LASTEXITCODE -ne 0) { throw "swiftc doesn't run" }

Push-Location $repo
try {
    $clang = Join-Path (Split-Path (Get-Command swiftc).Source) "clang.exe"
    & $clang -O2 -DNDEBUG -DMINIZ_NO_STDIO -DMINIZ_NO_TIME -DMINIZ_NO_ARCHIVE_APIS -DMINIZ_NO_ZLIB_COMPATIBLE_NAMES -c "$miniz\miniz.c" -o "$work\miniz.o"
    if ($LASTEXITCODE -ne 0) { throw "miniz didn't compile" }
    $flags = @("-swift-version", "5", "-O", "-wmo", "-I", "Reconstruct/PDFium", "-I", "Reconstruct/miniz", "-Xcc", "-I$pdfium\include", "-Xcc", "-I$miniz",
               "-L", "$pdfium\lib", "-Xlinker", "/STACK:16777216", "$work\miniz.o")
    $shared = @(Get-ChildItem Reconstruct/Sources/Core/*.swift, Reconstruct/Sources/Engine/*.swift, Reconstruct/Sources/Compare/*.swift | ForEach-Object FullName)
    & swiftc @flags @shared (Get-Item Reconstruct/Sources/Tool/main.swift).FullName -o "$work\pdf2tex.exe"
    if ($LASTEXITCODE -ne 0) { throw "pdf2tex didn't compile" }
    if ($Tests) {
        & swiftc @flags @shared @(Get-ChildItem Reconstruct/Sources/Tests/*.swift | ForEach-Object FullName) -o "$work\pdf2tex-tests.exe"
        if ($LASTEXITCODE -ne 0) { throw "pdf2tex-tests didn't compile" }
    }
} finally { Pop-Location }

# The libraries it loads, and the ones those load: PDFium, Swift's runtime and the Visual C++ runtime,
# so it runs on a computer that has neither. Windows' own are left out.
$vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -property installationPath
$dumpbin = Get-ChildItem "$vs\VC\Tools\MSVC\*\bin\Hostx64\x64\dumpbin.exe" | Select-Object -Last 1
$places = @("$pdfium\bin")
$places += @($env:Path -split ";" | Where-Object { $_ -and (Test-Path (Join-Path $_ "swiftCore.dll")) })
$places += @(Get-ChildItem "$vs\VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT" -Directory | Sort-Object FullName -Descending | ForEach-Object FullName)
if (Test-Path $out) { Remove-Item -Recurse $out }
New-Item -ItemType Directory -Force $out | Out-Null
Copy-Item "$work\pdf2tex.exe" $out
$queue = [Collections.Generic.Queue[string]]::new(); $queue.Enqueue("$out\pdf2tex.exe")
$done = @{}
while ($queue.Count) {
    $file = $queue.Dequeue()
    foreach ($line in & $dumpbin /nologo /dependents $file) {
        $name = $line.Trim()
        if ($name -notmatch '^[\w.+-]+\.dll$' -or $done[$name]) { continue }
        $done[$name] = $true
        $from = $places | ForEach-Object { Join-Path $_ $name } | Where-Object { Test-Path $_ } | Select-Object -First 1
        if (-not $from) {
            if (-not (Test-Path "$env:SystemRoot\System32\$name") -and $name -notlike "api-ms-win-*") { throw "$name, which $(Split-Path -Leaf $file) needs, wasn't found" }
            continue
        }
        Copy-Item $from $out
        $queue.Enqueue((Join-Path $out $name))
    }
}
Get-ChildItem $out | Sort-Object Length -Descending | Format-Table Name, Length | Out-String | Write-Host
Write-Host ("{0:N1} MB" -f ((Get-ChildItem $out | Measure-Object Length -Sum).Sum / 1MB))
$version = & "$out\pdf2tex.exe" version
if ($LASTEXITCODE -ne 0) { throw "The built pdf2tex.exe doesn't run" }
Write-Host $version
