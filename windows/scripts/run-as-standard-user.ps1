# Runs a program as a new non-administrator account and prints its output. For CI: MiKTeX
# refuses to run with administrator rights, and GitHub's Windows runner is an administrator.
#   run-as-standard-user.ps1 -Program <exe> -Arguments "<args>" [-Environment @{NAME="value"}]
param([string]$Program, [string]$Arguments = "", [hashtable]$Environment = @{})
$ErrorActionPreference = "Stop"
$name = "bivio-ci"
$password = [guid]::NewGuid().ToString() + "aA1!"
if (-not (Get-LocalUser -Name $name -ErrorAction SilentlyContinue)) {
    New-LocalUser -Name $name -Password (ConvertTo-SecureString $password -AsPlainText -Force) -PasswordNeverExpires | Out-Null
} else {
    Set-LocalUser -Name $name -Password (ConvertTo-SecureString $password -AsPlainText -Force)
}
# The program and what it needs must be readable by that account: a shared folder.
$shared = "C:\bivio-ci"
New-Item -ItemType Directory -Force $shared | Out-Null
icacls $shared /grant "${name}:(OI)(CI)F" | Out-Null
$copy = Join-Path $shared (Split-Path $Program -Leaf)
Copy-Item $Program $copy -Force
$out = Join-Path $shared "out.txt"
$err = Join-Path $shared "err.txt"
$script = Join-Path $shared "run.cmd"
$lines = @("@echo off")
foreach ($k in $Environment.Keys) { $lines += "set `"$k=$($Environment[$k])`"" }
$lines += "set `"TEMP=$shared\temp`"", "set `"TMP=$shared\temp`"", "mkdir `"$shared\temp`" 2>nul"
$lines += "`"$copy`" $Arguments > `"$out`" 2> `"$err`""
$lines += "exit /b %ERRORLEVEL%"
$lines | Set-Content -Encoding ascii $script
$cred = New-Object System.Management.Automation.PSCredential($name, (ConvertTo-SecureString $password -AsPlainText -Force))
$p = Start-Process -FilePath "cmd.exe" -ArgumentList "/c `"$script`"" -Credential $cred -LoadUserProfile -WorkingDirectory $shared -Wait -PassThru -WindowStyle Hidden
Get-Content $out, $err -ErrorAction SilentlyContinue | Out-Host
Write-Host "Exit code: $($p.ExitCode)"
exit $p.ExitCode
