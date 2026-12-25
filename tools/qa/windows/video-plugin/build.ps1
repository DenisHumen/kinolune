# SPDX-License-Identifier: MPL-2.0
# Builds resize_race.exe and resize_leak.exe from the video plugin of this tree.
#   -App   the app folder of a tree where the app was built (profile or debug):
#          its libmpv, ANGLE and Flutter headers are used
#   -Out   where the programs and the two sets of DLLs go
param(
  [string]$App = "$PSScriptRoot\..\..\..\..\clients\flutter\app",
  [string]$Out = "$env:TEMP\kinolune-video-plugin"
)
$ErrorActionPreference = 'Stop'
$App = (Resolve-Path $App).Path
$plugin = (Resolve-Path "$PSScriptRoot\..\..\..\..\clients\flutter\packages\media_kit_video\windows").Path
$build = "$App\build\windows\x64"
$engine = "$App\windows\flutter\ephemeral"
$wrapper = "$engine\cpp_client_wrapper"
foreach ($p in "$build\libmpv\libmpv.dll.a", "$build\ANGLE", $wrapper) {
  if (-not (Test-Path $p)) { throw "no $p - build the app for Windows first" }
}
$vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -property installationPath
New-Item -ItemType Directory -Force $Out | Out-Null
$dll = Get-ChildItem $build -Recurse -Filter 'libEGL.dll' | Select-Object -First 1
Copy-Item "$build\libmpv\*.dll", "$($dll.DirectoryName)\libEGL.dll", "$($dll.DirectoryName)\libGLESv2.dll" $Out

$flags = '/nologo /Zi /EHsc /O2 /MD /std:c++17 /DUNICODE /D_UNICODE /DNOMINMAX /DFLUTTER_DESKTOP_LIBRARY'
$include = "/I`"$plugin`" /I`"$build\libmpv\include`" /I`"$build\libmpv\include\mpv`" /I`"$build\ANGLE\include`" /I`"$engine`" /I`"$wrapper\include`""
$angle = "`"$plugin\angle_surface_manager.cc`" `"$plugin\utils.cc`""
$angleLibs = "`"$build\ANGLE\lib\libEGL.dll.lib`" `"$build\ANGLE\lib\libGLESv2.dll.lib`" user32.lib"
# FORCE:UNRESOLVED: the program stands in for the few engine calls it needs.
$lines = @(
  '@echo off',
  "call `"$vs\VC\Auxiliary\Build\vcvars64.bat`" >nul || exit /b 1",
  "cl $flags $include `"$PSScriptRoot\resize_leak.cc`" $angle /link /DEBUG $angleLibs || exit /b 1",
  "cl $flags $include `"$PSScriptRoot\resize_race.cc`" `"$plugin\video_output.cc`" $angle `"$wrapper\core_implementations.cc`" `"$wrapper\plugin_registrar.cc`" /link /DEBUG /OPT:REF /FORCE:UNRESOLVED `"$build\libmpv\libmpv.dll.a`" $angleLibs winmm.lib"
)
Set-Content "$Out\build.cmd" $lines -Encoding ascii
Push-Location $Out
# The linker names every engine call it leaves out: into the log.
try { & "$Out\build.cmd" > build.log; $code = $LASTEXITCODE } finally { Pop-Location }
if ($code -ne 0) { Get-Content "$Out\build.log" -Tail 20; throw "the build failed ($code)" }
"built: $Out\resize_race.exe, $Out\resize_leak.exe"
