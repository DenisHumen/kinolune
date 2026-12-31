# SPDX-License-Identifier: MPL-2.0
#
# The way of an update on a clean Windows, as a person goes it (UPD-03…49):
# the released version before the last one is installed, finds the last one on
# GitHub by itself, downloads and verifies it, and becomes it. For a machine
# of its own (GitHub Actions): it installs over the Kinolune that is there.
#
#   update-live.ps1 -Old 0.1.0-alpha.30 -New 0.1.0-alpha.31 -Setup <old setup.exe> -Out <folder>
param(
  [Parameter(Mandatory)] [string]$Old,
  [Parameter(Mandatory)] [string]$New,
  [Parameter(Mandatory)] [string]$Setup,
  [Parameter(Mandatory)] [string]$Out
)
$ErrorActionPreference = 'Stop'
if (-not $env:CI) { throw 'only on a machine of its own: this replaces the installed Kinolune' }
$kq = Join-Path $PSScriptRoot 'kq.ps1'
$app = Join-Path $env:LOCALAPPDATA 'Programs\Kinolune'
$exe = Join-Path $app 'Kinolune.exe'
New-Item -ItemType Directory -Force $Out | Out-Null
$results = [System.Collections.Generic.List[string]]::new()
$script:n = 0

function Kq { & powershell -NoProfile -ExecutionPolicy Bypass -File $kq @args 2>&1 | ForEach-Object { "$_" } }
function Look([string]$name) {
  $script:n++
  $file = Join-Path $Out ('{0:d2}-{1}' -f $script:n, $name)
  Kq texts | Set-Content -Encoding utf8 "$file.txt"
  $shot = Kq shot $name | Select-String -Pattern '\S+\.png' | Select-Object -First 1
  if ($shot -and (Test-Path $shot.Matches[0].Value)) { Copy-Item $shot.Matches[0].Value "$file.png" }
}
function Step([string]$id, [string]$what, [scriptblock]$do) {
  $t = [Diagnostics.Stopwatch]::StartNew()
  try { & $do; $line = "PASS $id $what" } catch { $line = "FAIL $id $what : $($_.Exception.Message)" }
  $line = "$line ($([int]$t.Elapsed.TotalSeconds) s)"
  $results.Add($line); Write-Host $line
  Look $id
}
function Wait-Text([string]$text, [int]$seconds) {
  $r = Kq wait $text -Timeout $seconds
  if (($r -join "`n") -notmatch 'shown after') { throw "no '$text' in $seconds s" }
}
function Click([string]$text) {
  $r = Kq click $text
  if (($r -join "`n") -match 'FAIL|not found') { throw "cannot click '$text': $($r | Select-Object -Last 1)" }
}
function Version { (Get-Item $exe).VersionInfo.ProductVersion }
function Install-Old {
  Get-Process Kinolune -ErrorAction SilentlyContinue | Stop-Process -Force
  $p = Start-Process $Setup -Wait -PassThru -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART'
  if ($p.ExitCode -ne 0) { throw "setup exit $($p.ExitCode)" }
  if (-not (Until 30 { (Version) -like "$Old*" })) { throw "version $(Version)" }
}
function Until([int]$seconds, [scriptblock]$ok) {
  $end = (Get-Date).AddSeconds($seconds)
  while ((Get-Date) -lt $end) { if (& $ok) { return $true }; Start-Sleep 1 }
  return $false
}
function Open-About {
  Click 'Settings'; Start-Sleep 2
  Click 'About'; Start-Sleep 2
  Click 'About Kinolune'; Start-Sleep 2
}

Step 'install' "setup $Old" { Install-Old; if ((Version) -notlike "$Old*") { throw "version $(Version)" } }
Step 'start' 'first start' { Kq start -Fresh -Exe $exe | Out-Null; Wait-Text 'Skip' 60 }
Step 'skip' 'the first run is skipped' { Click 'Skip'; Wait-Text 'Settings' 30 }
Step 'UPD-03' 'About says what is installed' { Open-About; Wait-Text "Installed: $Old" 20 }
Step 'UPD-21' 'downloaded and verified by itself' { Wait-Text "$New is ready" 120 }
Step 'UPD-09' 'Restart: the new version runs, with the same profile' {
  Click 'Restart'
  $r = Kq adopt -Timeout 90
  if (($r -join "`n") -notmatch 'came back by itself') { throw "did not come back: $($r | Select-Object -First 1)" }
  if ((Version) -notlike "$New*") { throw "still $(Version)" }
  if ((Kq texts) -match '\] Skip') { throw 'the first run again: the profile is lost' }
}
Step 'UPD-38' 'the new version says so once' { Wait-Text "updated to $New" 15 }
Step 'UPD-44' 'what is new is a list' { Click "What's new"; Start-Sleep 2 }
Step 'UPD-04' 'the last version is told' {
  # The list hangs over the page until it is closed.
  Click 'Dismiss'; Start-Sleep 1
  Open-About; Click 'Check for updates'; Wait-Text 'latest version' 30
}
Kq stop | Out-Null

# UPD-49: closed with an update ready, and opened again at once.
Step 'UPD-49-install' "setup $Old again" { Install-Old }
Step 'UPD-49-ready' 'an update is ready' {
  $r = Kq start -Fresh -Kill -Exe $exe
  if (($r -join "`n") -notmatch 'window after') { throw "no start: $($r | Select-Object -First 1)" }
  Wait-Text 'Skip' 60; Click 'Skip'; Wait-Text 'Settings' 30; Open-About
  Wait-Text "$New is ready" 120
}
Step 'UPD-49' 'closed and opened at once: it runs a minute later' {
  $p = Get-Process Kinolune | Select-Object -First 1
  $p.CloseMainWindow() | Out-Null
  if (-not $p.WaitForExit(20000)) { throw 'does not close' }
  Start-Process $exe
  Start-Sleep 75
  $now = Get-Process Kinolune -ErrorAction SilentlyContinue
  if (-not $now) { throw 'gone a minute later' }
  if (-not ($now | Where-Object MainWindowHandle -ne 0)) { throw 'no window' }
  Kq adopt | Out-Null
  Write-Host "version now $(Version)"
}
Kq stop | Out-Null

$results | Set-Content -Encoding utf8 (Join-Path $Out 'results.txt')
$runs = Join-Path $env:LOCALAPPDATA 'kinolune-qa'
if (Test-Path $runs) { Copy-Item $runs (Join-Path $Out 'kq') -Recurse -ErrorAction SilentlyContinue }
if ($results -match '^FAIL') { exit 1 }
