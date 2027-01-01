# SPDX-License-Identifier: MPL-2.0
#
# What the checks of an installed Kinolune on a clean Windows share
# (update-live.ps1, upgrade-over.ps1). Dot-sourced: takes $Out, $Old and $Setup
# of the script that reads it.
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
  if (($r -join "`n") -match 'FAIL|not found|nothing on screen') { throw "cannot click '$text': $($r | Select-Object -Last 1)" }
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
function End-Live {
  $results | Set-Content -Encoding utf8 (Join-Path $Out 'results.txt')
  $runs = Join-Path $env:LOCALAPPDATA 'kinolune-qa'
  if (Test-Path $runs) { Copy-Item $runs (Join-Path $Out 'kq') -Recurse -ErrorAction SilentlyContinue }
  if ($results -match '^FAIL') { exit 1 }
}
