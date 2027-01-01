<!-- SPDX-License-Identifier: MPL-2.0 -->

# Troubleshooting

The app does not see a computer, a NAS or a server? There is [a step-by-step guide](24-step-not-found.md) for that.

## Reporting a problem

1. Repeat what does not work.
2. Settings → Diagnostics → **Export diagnostic report**. Kinolune saves a zip archive with logs and crash reports (usually to Downloads) and shows where.
3. Press **Open GitHub issue** — a pre-filled bug report opens in your browser. Describe what you did and what happened, and attach the archive.

Kinolune never sends anything by itself. You can open and read the archive first: passwords and keys are masked in the logs, but the names of your files and folders are there — remove anything you do not want to share. GitHub issues are public.

Logs are written while "Keep logs and crash reports" is on. "Delete logs and crash reports" erases them.

## Common questions

**A movie got the wrong title.** Open its page → "Fix match" and pick the right one. Renaming the file works too, for example "Title (2021).mkv": the next scan recognises it by its new name. More in [Recognition](03-recognition.md).

**Episodes are in the wrong places.** "Fix match" → "Type and numbering" → "Change numbering", or choose another episode order on the show page.

**New files do not appear.** Settings → Library & sources → "Scan now", or "Rescan" on the Sources screen. Check that "Add files to the library" is on for that source.

**Grey tiles instead of films.** The page is still loading: the tiles stand where the posters, episodes or rows are about to appear. It usually takes a fraction of a second. If it takes longer, a server or a disk is waking up or the network is slow: wait, or press "Check connection" on the Sources screen.

**A network folder shows "Unavailable".** Press "Check connection" on the Sources screen and read the reason. Make sure the computer or NAS is on and on the same network. For SMB servers that hide their share list, type the share name ([Sources](02-sources.md#hidden-shares)).

**Video stutters over the network.** "Speed test" on the Sources screen tells you whether the speed is enough for 4K. For a trip, download the movie beforehand.

**"This file can't be played".** The message gives the reason: a copy-protected disc or image, or a rare format. An ISO image plays from the library: add its folder as a source. For Blu-ray folders (`BDMV`) the longest playlist plays.

**Kinolune does not notice the disc in the drive.** Wait half a minute: the drive has to read it. On Linux your user must be allowed to read the drive (usually the `cdrom` group, `optical` on Arch). For a disc in the server see [the server](13-server.md#a-disc-in-the-servers-drive). A disc with photos or documents, and a damaged one, are not shown.

**No sound, or the wrong subtitles.** Choose the track in the Audio or Subtitles tab — the choice is remembered for the show. Automatic choice is in Settings → Playback → Languages and sound.

**Linux: "Video playback needs the mpv library".** This only happens with self-built copies: the AppImage and the packages already include libmpv. Install libmpv with your package manager as the bar suggests.

**Linux: a warning that passwords are kept in an encrypted file.** The system has no Secret Service (GNOME Keyring or KWallet). Kinolune works and keeps passwords in an encrypted file. To use the system storage, install and run GNOME Keyring or KWallet.

**Linux with an NVIDIA card: the window is black, the interface only in a corner.** This happened on the NVIDIA proprietary driver before the BUG-068 fix: update Kinolune. Newer versions apply the workaround by themselves; if the corner stays, start Kinolune from a terminal with software OpenGL: `__EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json LIBGL_ALWAYS_SOFTWARE=1 kinolune` (slower, without the graphics card) and report the problem (above). `KINOLUNE_GL_LAYER_FIX=0` turns the workaround off, for checks only.

**Linux: the app closes when a Twitch clip or stream opens ("Could not create GBM EGL display").** The WebKitGTK web view could not start its accelerated output. On NVIDIA, without `/dev/dri/renderD*` and with software OpenGL forced, Kinolune turns it off by itself (`WEBKIT_DISABLE_DMABUF_RENDERER=1`). On another graphics card start `WEBKIT_DISABLE_DMABUF_RENDERER=1 kinolune` and report the problem. If you set the variable yourself, Kinolune keeps your value: `WEBKIT_DISABLE_DMABUF_RENDERER=0` keeps the accelerated output on.

**Simplified mode: only "Folder on this device" is available.** The Kinolune core did not start. Reinstall the app from the releases page; if that does not help, report the problem (above).

**Android: "App not installed" when updating.** The old version was signed with a different key. Uninstall it and install the new one.

**Windows: "Windows protected your PC".** More info → Run anyway. See [Installing](01-install.md#windows).

**macOS: "Kinolune can't be opened".** See step 2 in [Installing](01-install.md#macos).

**The computer does not see the NAS in the list.** Type the address. On Windows, allow Kinolune on private networks in the firewall.

**A new device does not find the others.** Make sure that both are signed in to the same account, Kinolune is open on both and, without Kinolune+, they are on the same home network. On iPhone, iPad and Mac allow Kinolune to use the local network in the system settings. If somebody answered "No, it is not me" on the other device, take it back: Settings → Devices → Not let in. The other way is the [6-digit code](10-devices-and-tv.md#pair-two-devices-with-a-code).

**Devices do not pair.** Both must be on the same network, and the code is valid for a few minutes. Guest networks and "client isolation" on the router stop devices from seeing each other.

**Where is the version?** Settings → About → This build: the version, the build variant (full or store) and the core version. Include them in a bug report.
