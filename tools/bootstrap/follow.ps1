# SPDX-License-Identifier: MPL-2.0
#
# follow.sh for Windows (REPO-008): runs the bootstrap, does exactly what it
# prints, runs it again — until the machine is ready. For throwaway machines
# (bootstrap.yml): it installs system packages with winget.
#
#   powershell -File tools/bootstrap/follow.ps1 [bootstrap.ps1 arguments…]

if ($env:KINOLUNE_THROWAWAY_MACHINE -ne '1') {
    Write-Host 'follow.ps1 installs system packages; set KINOLUNE_THROWAWAY_MACHINE=1 on a throwaway machine'
    exit 2
}
$bootstrap = Join-Path $PSScriptRoot 'bootstrap.ps1'

# What an installer added to PATH is seen by new shells only.
function Update-Path {
    $new = @('Machine', 'User') | ForEach-Object { [Environment]::GetEnvironmentVariable('Path', $_) -split ';' }
    $env:PATH = (@($env:PATH -split ';') + $new | Where-Object { $_ } | Select-Object -Unique) -join ';'
}

foreach ($round in 1..3) {
    Write-Host "== bootstrap, round $round"
    Update-Path
    $out = @(& powershell -NoLogo -NoProfile -ExecutionPolicy Bypass -File $bootstrap @args | ForEach-Object { Write-Host $_; "$_" })
    if ($LASTEXITCODE -eq 0) { exit 0 }
    # The commands of the closing list; advice in words is for people.
    $todo = @($out | Where-Object { $_ -match '^  - (winget .*)$' } | ForEach-Object { $_.Substring(4) })
    if (-not $todo) { break }
    foreach ($command in $todo) {
        # Nobody is there to accept the terms of the winget source.
        $command = "$command --accept-source-agreements --accept-package-agreements --disable-interactivity"
        Write-Host "== > $command"
        & cmd /c $command
        if ($LASTEXITCODE -ne 0) { Write-Host "exit code $LASTEXITCODE" }
    }
}
Write-Host 'the bootstrap did not get the machine ready'
exit 1
