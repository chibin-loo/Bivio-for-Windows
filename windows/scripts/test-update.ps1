# Updates one installed version to the next, for real: builds 0.0.1 and 0.0.2 with a throwaway
# signing key, serves 0.0.2 from this computer, and lets the installed 0.0.1 update itself.
# First the same installer is offered as 0.0.3, which its signature doesn't cover: refused.
# For CI (windows.yml); it installs Bivio for the current user.
$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $PSScriptRoot          # windows/
$repo = Split-Path -Parent $here
$work = Join-Path $env:RUNNER_TEMP "update-test"
$served = Join-Path $work "served"
New-Item -ItemType Directory -Force $served | Out-Null
$port = 8765
Set-Location $here

npx tauri signer generate --ci -f -p "" -w "$work\test.key" | Out-Null
if ($LASTEXITCODE -ne 0) { throw "Couldn't create a signing key" }
$env:TAURI_SIGNING_PRIVATE_KEY = (Get-Content -Raw "$work\test.key").Trim()
$env:TAURI_SIGNING_PRIVATE_KEY_PASSWORD = ""
# Quick builds: what is tested is the update, not the app's speed or size.
$env:CARGO_PROFILE_RELEASE_LTO = "off"
$env:CARGO_PROFILE_RELEASE_CODEGEN_UNITS = "16"
$env:CARGO_PROFILE_RELEASE_OPT_LEVEL = "0"

function Build-Version([string]$version) {
    $config = @{
        version = $version
        plugins = @{ updater = @{
            pubkey = (Get-Content -Raw "$work\test.key.pub").Trim()
            endpoints = @("http://127.0.0.1:$port/latest.json")
            dangerousInsecureTransportProtocol = $true
        } }
        bundle = @{ createUpdaterArtifacts = $true; windows = @{ nsis = @{ compression = "none" } } }
    }
    $config | ConvertTo-Json -Depth 8 | Set-Content -Encoding utf8NoBOM "$work\$version.json"
    npx tauri build --config "$work\$version.json" | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "Building $version failed" }
    $setup = Get-ChildItem "target\release\bundle\nsis\*_${version}_*-setup.exe" | Select-Object -First 1
    Copy-Item $setup.FullName "$work\$version.exe"
    Copy-Item "$($setup.FullName).sig" "$work\$version.exe.sig"
}
Build-Version "0.0.2"
Build-Version "0.0.1"
Copy-Item "$work\0.0.2.exe" "$served\setup.exe"

function Publish-Manifest([string]$version) {
    @{
        version = $version; notes = "A test."; pub_date = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
        platforms = @{ "windows-x86_64" = @{ url = "http://127.0.0.1:$port/setup.exe"; signature = (Get-Content -Raw "$work\0.0.2.exe.sig").Trim() } }
    } | ConvertTo-Json -Depth 5 | Set-Content -Encoding utf8NoBOM "$served\latest.json"
}
@'
const http = require('http'), fs = require('fs'), path = require('path');
const [, , folder, port] = process.argv;
http.createServer((q, r) => {
  const file = path.join(folder, path.basename(q.url));
  console.log(q.method, q.url);
  if (!fs.existsSync(file)) { r.statusCode = 404; return r.end(); }
  r.setHeader('content-length', fs.statSync(file).size);
  fs.createReadStream(file).pipe(r);
}).listen(Number(port), '127.0.0.1');
'@ | Set-Content -Encoding utf8NoBOM "$work\serve.cjs"
$server = Start-Process node -ArgumentList "`"$work\serve.cjs`"", "`"$served`"", $port -PassThru -NoNewWindow

function Get-Bivio { Get-ChildItem "$env:LOCALAPPDATA\Bivio" -Filter *.exe | Where-Object { $_.Name -notmatch "uninstall|tectonic" } | Select-Object -First 1 }
function Start-UpdateTest([string]$sample) {
    Copy-Item -Recurse (Join-Path $repo "Examples\Sample Report") $sample
    $env:BIVIO_OPEN = $sample
    $env:BIVIO_SELFTEST = "$work\update-test.json"
    Remove-Item $env:BIVIO_SELFTEST -ErrorAction SilentlyContinue
    $app = Start-Process (Get-Bivio).FullName -PassThru
    if (-not $app.WaitForExit(180000)) { $app.Kill(); throw "The app neither updated nor reported" }
    if (Test-Path $env:BIVIO_SELFTEST) { Get-Content -Raw $env:BIVIO_SELFTEST } else { "" }
}

try {
    Start-Process "$work\0.0.1.exe" -ArgumentList "/S" -Wait
    if ((Get-Bivio).VersionInfo.ProductVersion -notlike "0.0.1*") { throw "0.0.1 isn't installed: $((Get-Bivio).VersionInfo.ProductVersion)" }

    Publish-Manifest "0.0.3"
    $report = Start-UpdateTest "$work\Refused Report"
    Write-Host "Offered 0.0.2 as 0.0.3: $report"
    if ($report -notmatch "couldn't be downloaded" -or (Get-Bivio).VersionInfo.ProductVersion -notlike "0.0.1*") { throw "An installer signed for another version must be refused" }

    Publish-Manifest "0.0.2"
    $sample = "$work\Updated Report"
    $report = Start-UpdateTest $sample
    if ($report) { throw "The update didn't start: $report" }
    $deadline = (Get-Date).AddMinutes(2)
    while ((Get-Date) -lt $deadline -and -not ((Get-Bivio).VersionInfo.ProductVersion -like "0.0.2*" -and (Get-Process -Name (Get-Bivio).BaseName -ErrorAction SilentlyContinue))) { Start-Sleep 1 }
    $now = Get-Bivio
    Write-Host "Installed now: $($now.VersionInfo.ProductVersion)"
    if ($now.VersionInfo.ProductVersion -notlike "0.0.2*") { throw "0.0.2 wasn't installed" }
    if (-not (Get-Process -Name $now.BaseName -ErrorAction SilentlyContinue)) { throw "The new version didn't start" }
    if ((Get-Content -Raw "$sample\report.tex") -notmatch "typed just before updating") { throw "The edit made just before updating was lost" }
    Write-Host "Updated from 0.0.1 to 0.0.2, with the last edit saved and the app open again."
} finally {
    Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue
    $app = Get-Bivio
    if ($app) { Get-Process -Name $app.BaseName -ErrorAction SilentlyContinue | Stop-Process -Force }
}
