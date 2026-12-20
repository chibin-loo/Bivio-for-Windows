# Gets a Windows build ready: downloads Tectonic (the built-in compiler) next to the app's
# sources and fills its package cache by compiling the warm-up documents and examples, so the
# installed app compiles ordinary documents without going online.
#
#   pwsh windows/scripts/prepare-windows.ps1
#
# Tectonic is pinned to the version the macOS build uses (scripts/build.sh). The download is
# checked against -Sha256 when given, else against the SHA-256 GitHub publishes for the release
# asset; with neither, it stops. Needs the GitHub CLI (gh), or $env:TECTONIC_ZIP naming a zip.
param([string]$Version = "0.17.0", [string]$Sha256 = $env:TECTONIC_SHA256)
$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $PSScriptRoot          # windows/
$repo = Split-Path -Parent $here                  # repository root
$bin = Join-Path $here "src-tauri\binaries"
$exe = Join-Path $bin "tectonic-x86_64-pc-windows-msvc.exe"
$cache = Join-Path $here "texcache"
New-Item -ItemType Directory -Force -Path $bin, $cache | Out-Null

if (-not (Test-Path $exe)) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("tectonic-" + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $tmp | Out-Null
    if ($env:TECTONIC_ZIP) {
        $zip = $env:TECTONIC_ZIP
    } else {
        $tag = "tectonic@$Version"
        $asset = "tectonic-$Version-x86_64-pc-windows-msvc.zip"
        Write-Host "Downloading $asset"
        gh release download $tag -R tectonic-typesetting/tectonic --pattern $asset --dir $tmp
        if ($LASTEXITCODE -ne 0) { throw "Couldn't download $asset" }
        $zip = Join-Path $tmp $asset
        if (-not $Sha256) {
            $digest = gh api "repos/tectonic-typesetting/tectonic/releases/tags/$([uri]::EscapeDataString($tag))" --jq ".assets[] | select(.name == `"$asset`") | .digest"
            if ($digest -like "sha256:*") { $Sha256 = $digest.Substring(7) }
        }
    }
    $actual = (Get-FileHash -Algorithm SHA256 $zip).Hash.ToLower()
    Write-Host "Tectonic zip SHA-256: $actual"
    if (-not $Sha256) { throw "No SHA-256 to check the Tectonic download against. Pass -Sha256 (or set TECTONIC_SHA256) after checking the value above." }
    if ($actual -ne $Sha256.ToLower()) { throw "The Tectonic download doesn't match its SHA-256 ($Sha256); not using it." }
    Expand-Archive -Path $zip -DestinationPath $tmp -Force
    Copy-Item (Get-ChildItem $tmp -Recurse -Filter tectonic.exe | Select-Object -First 1).FullName $exe
}
& $exe --version

# Warm the cache: the macOS build's warm-up documents (every size and shape of the core fonts,
# fontspec, AMS math), what the PDF import writes (TikZ among it) and the bundled examples.
# Downloads only what the cache lacks.
$env:TECTONIC_CACHE_DIR = $cache
$out = Join-Path ([IO.Path]::GetTempPath()) ("warmup-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $out | Out-Null
$docs = @(Get-ChildItem (Join-Path $repo "tests\cache-warmup") -Filter *.tex) +
        @(Get-Item (Join-Path $here "scripts\import-warmup.tex")) +
        @(Get-Item (Join-Path $repo "Examples\Welcome\main.tex")) +
        @(Get-Item (Join-Path $repo "Examples\Sample Report\report.tex"))
foreach ($doc in $docs) {
    Write-Host "Warming with $($doc.Name)"
    Push-Location $doc.DirectoryName
    try { & $exe --keep-logs --outdir $out $doc.FullName | Out-Host } finally { Pop-Location }
    if ($LASTEXITCODE -ne 0) { throw "Tectonic failed on $($doc.FullName)" }
}
# Check the warm cache works offline, as the app uses it.
Push-Location (Join-Path $repo "Examples\Welcome")
try { & $exe --only-cached --outdir $out main.tex | Out-Host } finally { Pop-Location }
if ($LASTEXITCODE -ne 0) { throw "The warm cache can't build the welcome document offline" }
$size = (Get-ChildItem $cache -Recurse | Measure-Object -Property Length -Sum).Sum / 1MB
Write-Host ("Cache ready: {0:N0} MB in {1}" -f $size, $cache)
