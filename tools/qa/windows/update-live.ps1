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
. (Join-Path $PSScriptRoot 'live.ps1')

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
  # As wide as the screen: the button is there without scrolling.
  Add-Type 'using System;using System.Runtime.InteropServices;public class W{[DllImport("user32.dll")]public static extern bool ShowWindow(IntPtr h,int n);}'
  [W]::ShowWindow((Get-Process Kinolune | Select-Object -First 1).MainWindowHandle, 3) | Out-Null; Start-Sleep 2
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

End-Live
