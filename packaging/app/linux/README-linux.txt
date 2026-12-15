SPDX-License-Identifier: MPL-2.0

Kinolune for Linux (x86_64)
===========================

Requirements: glibc 2.39 or newer (Ubuntu 24.04+), GTK 3, PulseAudio or
PipeWire, libva and EGL. libmpv and FFmpeg (our LGPL build) are included in lib/.
  Ubuntu/Debian:  sudo apt install libgtk-3-0 libva2 libva-drm2 libegl1 libpulse0
  Fedora:         sudo dnf install gtk3 libva mesa-libEGL pulseaudio-libs
  Arch:           sudo pacman -S gtk3 libva libglvnd libpulse

Twitch in the built-in browser (WebKitGTK) needs an H.264 decoder for
GStreamer; without one Twitch shows "Error #4000" on clips and streams:
  Ubuntu/Debian:  sudo apt install gstreamer1.0-libav gstreamer1.0-plugins-bad
  Fedora:         sudo dnf install gstreamer1-plugin-libav gstreamer1-plugin-openh264
  Arch:           sudo pacman -S gst-libav gst-plugins-bad

Run the executable in this directory (for example ./kinolune).

Kinolune runs as one copy per user: starting it again (or opening a file or a
kinolune:// link with it) brings the open window to the front. The AppImage's
app.kinolune.desktop registers kinolune:// links when your AppImage tool
integrates it into the menu.

Kinolune renders with Skia on Linux: Flutter's Impeller renderer draws only
part of the window on HiDPI screens. To try Impeller anyway, start it with
KINOLUNE_IMPELLER=1.

Licences: LICENSE (MPL-2.0) covers Kinolune itself; THIRD-PARTY-NOTICES.md and
licenses/ cover third-party code (licenses/FLUTTER-NOTICES.txt lists the
Flutter engine and every Dart package). licenses/libmpv/ covers the bundled
libmpv and FFmpeg (LGPL-2.1-or-later); their corresponding source is attached
to the same GitHub Release (kinolune-<version>-libmpv-sources.tar.xz).

Source code: https://github.com/DenisHumen/kinolune
