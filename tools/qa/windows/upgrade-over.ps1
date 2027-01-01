# SPDX-License-Identifier: MPL-2.0
#
# What a person has stays theirs when a new version is put over the old one:
# a folder with films, one of them watched and one a favourite, then the new
# setup over it, as the app's own update runs it. For a machine of its own
# (GitHub Actions). The new setup may be one that is not released yet.
#
#   upgrade-over.ps1 -Old 0.1.0-alpha.31 -Setup <old.exe> -New 0.1.0-alpha.32 -NewSetup <new.exe> -Film <any.mp4> -Out <folder>
param(
  [Parameter(Mandatory)] [string]$Old,
  [Parameter(Mandatory)] [string]$Setup,
  [Parameter(Mandatory)] [string]$New,
  [Parameter(Mandatory)] [string]$NewSetup,
  [Parameter(Mandatory)] [string]$Film,
  [Parameter(Mandatory)] [string]$Out
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'live.ps1')

$films = 'C:\Films'
$titles = 'Big Buck Bunny', 'Sintel', 'Tears of Steel'
New-Item -ItemType Directory -Force $films | Out-Null
Copy-Item $Film "$films\Big Buck Bunny (2008).mp4"
Copy-Item $Film "$films\Sintel (2010).mp4"
Copy-Item $Film "$films\Tears of Steel (2012).mp4"

function Menu-Of([string]$title, [string]$choice) {
  $r = Kq click $title -Right
  if (($r -join "`n") -match 'FAIL|nothing on screen') { throw "no card '$title'" }
  Start-Sleep 2
  Click $choice
  Start-Sleep 2
}
function See-All {
  Click 'Movies'
  foreach ($t in $titles) { Wait-Text $t 60 }
}

Step 'install' "setup $Old" { Install-Old }
Step 'start' 'first start' { Kq start -Fresh -Kill -Exe $exe | Out-Null; Wait-Text 'Skip' 60; Click 'Skip'; Wait-Text 'Settings' 30 }
Step 'dialog' 'a folder of this computer is asked for' {
  Click 'Add a source'; Start-Sleep 2
}
Step 'folder' 'the folder is typed in and scanned' {
  Click 'Folder on this device'; Start-Sleep 2
  Kq click 'Folder' -Role field | Out-Null; Start-Sleep 1
  Kq type $films | Out-Null; Start-Sleep 1
  if (((Kq texts) -join "`n") -match 'Choose a folder') { throw 'the folder is not typed in' }
  Click 'Add and scan'; Start-Sleep 5
}
Step 'films' 'the films are there' { See-All }
Step 'watched' 'one is watched' { Menu-Of 'Sintel' 'Mark as watched' }
Step 'favourite' 'one is a favourite' { Menu-Of 'Tears of Steel' 'Add to favorites' }

Step 'upgrade' "setup $New over it" {
  $p = Get-Process Kinolune | Select-Object -First 1
  $p.CloseMainWindow() | Out-Null
  if (-not $p.WaitForExit(20000)) { throw 'does not close' }
  # Not -Wait: it would wait for the app the setup starts too.
  $s = Start-Process $NewSetup -PassThru -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/UPDATE=1', '/RELAUNCH=1'
  $null = $s.Handle
  if (-not $s.WaitForExit(180000)) { throw 'the setup does not end' }
  if ($s.ExitCode -ne 0) { throw "setup exit $($s.ExitCode)" }
  $r = Kq adopt -Timeout 90
  if (($r -join "`n") -notmatch 'came back by itself') { throw "did not come back: $($r | Select-Object -First 1)" }
  if ((Version) -notlike "$New*") { throw "version $(Version)" }
}
Step 'kept-films' 'the films are still there' { See-All }
Step 'kept-watched' 'the watched one is still watched' {
  Kq click 'Sintel' -Right | Out-Null; Start-Sleep 2
  Wait-Text 'Mark as unwatched' 10
  Kq key Esc | Out-Null; Start-Sleep 1
}
Step 'kept-favourite' 'the favourite is still one' {
  Kq click 'Tears of Steel' -Right | Out-Null; Start-Sleep 2
  Wait-Text 'Remove from favorites' 10
  Kq key Esc | Out-Null
}
Step 'log' 'the journal has no error of the database' {
  $bad = Kq logs -Tail 400 | Select-String -CaseSensitive -Pattern '\bERROR\b|migration.*fail|database.*(damaged|corrupt)'
  if ($bad) { throw ($bad | Select-Object -First 1) }
}
Kq stop | Out-Null
End-Live
