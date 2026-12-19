# Installs a small TeX Live from one fixed mirror (mirror.ctan.org can redirect to one that
# shows a bot check) (scheme-basic plus the packages the tests use) for CI, into
# D:\texlive, unless it is already there (CI caches the folder).
param([string]$Root = "D:\texlive", [string]$Repository = "https://mirrors.mit.edu/CTAN/systems/texlive/tlnet")
$ErrorActionPreference = "Stop"
$bin = Join-Path $Root "bin\windows"
if (-not (Test-Path (Join-Path $bin "pdflatex.exe"))) {
    $tmp = Join-Path $env:RUNNER_TEMP "install-tl"
    New-Item -ItemType Directory -Force $tmp | Out-Null
    Invoke-WebRequest "$Repository/install-tl.zip" -OutFile "$tmp\install-tl.zip"
    Expand-Archive "$tmp\install-tl.zip" -DestinationPath $tmp -Force
    $dir = (Get-ChildItem $tmp -Directory -Filter "install-tl-*" | Select-Object -First 1).FullName
    $r = $Root -replace '\\', '/'
    @"
selected_scheme scheme-basic
TEXDIR $r
TEXMFLOCAL $r/texmf-local
TEXMFSYSCONFIG $r/texmf-config
TEXMFSYSVAR $r/texmf-var
instopt_adjustpath 0
instopt_adjustrepo 0
tlpdbopt_autobackup 0
tlpdbopt_install_docfiles 0
tlpdbopt_install_srcfiles 0
"@ | Set-Content -Encoding ascii "$tmp\profile.txt"
    & "$dir\install-tl-windows.bat" -no-gui -repository $Repository -profile "$tmp\profile.txt"
    if (-not (Test-Path (Join-Path $bin "pdflatex.exe"))) { throw "TeX Live didn't install" }
    & (Join-Path $bin "tlmgr.bat") install geometry booktabs listings xcolor hyperref amsfonts
}
& (Join-Path $bin "pdflatex.exe") --version | Select-Object -First 1
"BIVIO_TEXLIVE_BIN=$bin" | Out-File -FilePath $env:GITHUB_ENV -Append -Encoding utf8
