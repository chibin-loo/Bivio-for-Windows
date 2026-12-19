# Puts the part of a log that explains a failed CI step on the run's page, as error annotations:
# what each failing test said (Rust panics), or else the log's last lines.
param([string]$Title, [string]$Path)
$lines = @(Get-Content $Path -ErrorAction SilentlyContinue)
$parts = @()
for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -match "panicked at") { $parts += , ($lines[$i..([Math]::Min($i + 25, $lines.Count - 1))] -join "`n") }
}
if (-not $parts) { $parts = @(($lines | Select-Object -Last 45) -join "`n") }
foreach ($part in $parts | Select-Object -First 8) {
    $text = $part.Substring(0, [Math]::Min(6000, $part.Length)) -replace "%", "%25" -replace "`r", "" -replace "`n", "%0A"
    Write-Host "::error title=$Title::$text"
}
