SPDX-License-Identifier: MPL-2.0

Kinolune for macOS (Apple silicon and Intel, macOS 12 or newer)
================================================================

This build is signed with an Apple Developer ID and notarized by Apple. Open
kinolune-<version>-macos-<arch>.dmg, drag Kinolune.app onto the Applications
link next to it and start it from there.

macOS may ask whether Kinolune may find devices on the local network (for
shared folders, media servers and sync) and access folders such as Downloads
or Documents when you add them: allow it for those features to work.

libmpv, FFmpeg (our LGPL build) and libsmb2 are included in the app.

Licences: LICENSE (MPL-2.0) covers Kinolune itself; THIRD-PARTY-NOTICES.md and
the files next to it cover third-party code. libmpv/ covers the bundled libmpv
and FFmpeg (LGPL-2.1-or-later), libsmb2/ the bundled libsmb2
(LGPL-2.1-or-later); their corresponding source is attached to the same
GitHub Release. All of this is in Kinolune.app/Contents/Resources/licenses.

Source code: https://github.com/DenisHumen/kinolune
