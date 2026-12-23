# SPDX-License-Identifier: MPL-2.0
<#
.SYNOPSIS
  Cold start of a Windows build, several runs (UI-076; Linux and Android:
  tool/start_bench.sh).

.DESCRIPTION
  Starts the build with KINOLUNE_STARTUP_PROBE=exit: it prints when the
  first frame and Home were drawn, counted from the process start, and the
  steps of the start, then quits. Prints one line per run with the load of
  the computer before it (a busy computer measures the others), then the
  median and the best, then the steps of the median run.

  Only a build with a profile of its own: a test build is one whose
  CompanyName in windows/runner/Runner.rc is not `app.kinolune`. The
  installed app and the user's library are refused.

  -High gives the app a high priority: closer to a free computer when
  others work on this one. Say so next to the numbers.

.EXAMPLE
  powershell -File tool/start_bench.ps1 -Exe build\windows\x64\runner\Release\Kinolune.exe -Runs 7
#>
param(
  [Parameter(Mandatory)][string]$Exe,
  [int]$Runs = 7,
  [int]$TimeoutSeconds = 60,
  [switch]$High
)
$ErrorActionPreference = 'Stop'
$Exe = (Resolve-Path $Exe).Path
$company = (Get-Item $Exe).VersionInfo.CompanyName
if ($company -eq 'app.kinolune') {
  throw "refused: $Exe uses the profile of the installed app; build with another CompanyName"
}
$out = [IO.Path]::GetTempFileName()
$err = [IO.Path]::GetTempFileName()
$all = @()
$env:KINOLUNE_STARTUP_PROBE = 'exit'
try {
  for ($i = 1; $i -le $Runs; $i++) {
    $load = (Get-CimInstance Win32_Processor | Measure-Object LoadPercentage -Average).Average
    if ($High) {
      $p = Start-Process cmd.exe -PassThru -WindowStyle Hidden -ArgumentList "/c start `"`" /high /b /wait `"$Exe`" > `"$out`" 2> `"$err`""
    } else {
      $p = Start-Process $Exe -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
    }
    if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
      $p.Kill(); $p.WaitForExit(); Write-Output "run ${i}: no answer in $TimeoutSeconds s"; continue
    }
    $lines = @(Get-Content $out | Where-Object { $_ -match 'KINOLUNE_START ' } |
        ForEach-Object { $_ -replace '^.*KINOLUNE_START ', '' })
    $first = [int](($lines -match '^first_frame_ms=')[0] -replace '\D')
    $homeMs = [int](($lines -match '^home_ms=')[0] -replace '\D')
    $all += [pscustomobject]@{ First = $first; Home = $homeMs; Load = $load; Lines = $lines }
    Write-Output "run ${i}: first frame $first ms, home $homeMs ms, load $load %"
  }
} finally {
  $env:KINOLUNE_STARTUP_PROBE = $null
  Remove-Item $out, $err -ErrorAction SilentlyContinue
}
if (-not $all) { throw 'no run answered' }
$byHome = @($all | Sort-Object Home)
$median = $byHome[[math]::Floor(($byHome.Count - 1) / 2)]
Write-Output "median: first frame $($median.First) ms, home $($median.Home) ms; best home $($byHome[0].Home) ms"
$median.Lines
