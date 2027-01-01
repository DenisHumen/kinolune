<!-- SPDX-License-Identifier: MPL-2.0 -->

# Sources: folders, NAS and media servers

A source is where your files live: a folder on the device, a shared folder on a computer or NAS, or a media server. Kinolune reads files straight from there; it copies nothing anywhere and deletes nothing.

One source can hold everything mixed together: movies, shows, anime, music, audiobooks, phone clips. Kinolune works out the type of each file by itself (see [Recognition](03-recognition.md)).

![Choosing a source type (the app is shown in Russian)](../../screenshots/progress/net-006/02-kinds-desktop.png)

## Adding a source

1. Settings → Library & sources → **Add source** (or the "Add your first source" step of the setup assistant).
2. At the top, under "On this network", Kinolune lists the shared folders and servers it found. Pick one and the address is filled in. If the list is empty, choose a place under "Where are your files?": "Computer or NAS", "Media server" or "Cloud".
3. Fill in the form and press "Add and scan". Kinolune checks the connection, scans the files and starts recognising titles. Progress is shown in the side menu, in Settings and on the Sources screen.

The films are on another computer and the list is empty? Press **"Films on another computer?"** at the bottom of the window: Kinolune shows step by step how to share them from Windows, a Mac or a NAS, or to set up a server on Linux, and then finds them on the network ([the same in words](13-server.md)).

Supported: folder on this device, SMB (Windows, NAS), WebDAV, SFTP, FTP/FTPS, NFS, Plex, Jellyfin, Emby, Subsonic (Navidrome), DLNA/UPnP servers and M3U playlists.

Never done this before? There are guides with one action and a picture in every step: [Windows](16-step-windows-folder.md), [Mac](17-step-mac-folder.md), [Linux](18-step-linux-folder.md), [a NAS or a router](19-step-nas-router.md), [Plex, Jellyfin, Emby](23-step-media-servers.md).

### Common form fields

- **Display name (optional)** — how the source is labelled. Empty means a name from the address.
- **User name** and **Password** — for signing in. The password is kept in the system's secure storage (Keychain, Android Keystore, Windows Credential Manager, Secret Service on Linux). When you edit a source, an empty password field keeps the saved password.
- **Add files to the library** — turn off to only browse the source with "Browse files", without scanning.
- **Rescan automatically** — Kinolune notices new files by itself.
- **Sync to my devices** — the source appears on your paired devices (see [Devices](10-devices-and-tv.md)). The password is sent only with "Include the password"; it travels encrypted.
- **Advanced** — rare settings: domain, protocol version, encryption and signing for SMB; certificate fingerprint for WebDAV and FTP; keys for SFTP.

## Folder on this device

Press "Browse…" and pick a folder, or type the full path. On Android, Kinolune asks for access to video, audio and storage; without it the files cannot be read.

A network folder mounted by the system (a mapped drive on Windows, a mounted share on Linux) can also be added as an ordinary folder.

A folder is in the library once. If a folder inside the chosen one, or around it, is already added, Kinolune refuses the second one so that files do not appear twice. To replace the inner folder with the outer one, delete its source first.

## SMB shared folder (Windows, NAS)

SMB is added with a three-step assistant.

1. **Where are the files?** Pick a computer or NAS under "Found on your network", or type the "Computer or NAS address". A name, an IP address or a whole folder address works: `\\nas\video\Movies` or `smb://nas/video/Movies` — Kinolune sorts it out. If you know the folder path, type it in "Folder path (if you know it)".
2. **Sign in.** Enter the user name and password for the share. If the share is open to everyone, turn on "No password (guest)". Press "Connect".
3. **Choose a folder.** Open the shared folder and, if needed, a folder inside it, then press **Use this folder**.

If you typed a path in step 1, Kinolune opens that folder for you.

### Hidden shares

Some servers do not show their list of shared folders (hidden shares ending in `$`, Samba settings, NAS policy). Step 3 then says "The server does not show its list of shared folders" and offers a **Shared folder name** field. Type the name exactly as it appears in `\\server\name` or in the NAS settings (for example `video` or `media$`) and press Open. You can also paste `\\server\name\folder` as a whole.

### If it does not work

- **The computer is not listed.** Type the address. On Windows, allow Kinolune on private networks in the firewall.
- **The server does not allow guests.** Turn off "No password" and sign in with a name and password.
- **Wrong password or no answer** — the reason appears in a red box; "Details" shows the technical text (the password is hidden).
- **No shared folders visible for this user.** Check the user's rights on the server or type the share name.
- If a source later reports "no shared folder" or "folder not found", press "Choose a folder" on the Sources screen and pick it again — no need to retype the password.

## WebDAV, SFTP, FTP

Type the "Server address" with its scheme:

- WebDAV — `https://server/path` (or `http://`);
- SFTP — `sftp://server/path`;
- FTP — `ftp://server/path`, or `ftps://server/path` for an encrypted connection.

Do not put the user name into the address; it has its own field.

**SFTP.** Instead of a password you can give a private key. The "Server key" field can stay empty: the server's key is remembered on the first connection, and if it changes later Kinolune refuses to connect and warns you. Old RSA keys are rejected by default; if your server only offers them, turn on Settings → Library & sources → RSA keys for SFTP.

**WebDAV and FTPS with a self-signed certificate.** Enter the certificate fingerprint under "Advanced", and Kinolune trusts only that certificate.

## NFS

Enter the server and the path of the export: `nfs://nas.local/volume1/Video`. `nas.local:/volume1/Video` works too. NFSv3 and NFSv4 are supported; the version is picked automatically. The source is read-only.

1. Turn on NFS on the NAS and allow the folder for your device's address (Synology: Control Panel → Shared Folder → Edit → NFS Permissions).
2. NFS has no passwords: the server decides by the device's address and a user number. If access is denied, fill in **User number** — `1000`, or with the group `1000:100`. `id` on the server shows them.
3. If the server refuses this device, allow connections from ports above 1024 for the export (the `insecure` option; on Synology "Allow connections from non-privileged ports"). Android and Linux almost always need it.

Exports with Kerberos (`sec=krb5`) are not supported yet. NFS does not encrypt data: use it only in your home network.

## Jellyfin and Emby

Kinolune shows the movies, shows and music of your Jellyfin or Emby server in its own library and marks what you watched on the server too.

1. Add source → **Jellyfin server** or **Emby server**.
2. "Server address" — the address you open the server with in a browser, for example `http://server:8096` (`http://` is added if you omit the scheme).
3. "Other addresses" — optional fallbacks, one per line, for example an outside address for watching away from home. If the main one does not answer, Kinolune tries these.
4. Sign in:
   - **Password** — your Jellyfin or Emby user name and password. Emby needs a local server user; Emby Connect is not supported.
   - **Quick Connect** (Jellyfin only) — press "Get a code" and enter the code in another Jellyfin app where you are signed in: Settings → Quick Connect. The source is added by itself. If Quick Connect is turned off on the server, sign in with the password.

Kinolune keeps only the server's access key, not your password. The address and name can be changed later with "Edit" without signing in again.

## Subsonic and Navidrome

For Subsonic, OpenSubsonic and Navidrome music servers. Enter the address, the user name and password, or turn on "Sign in with an API key". Kinolune checks the sign-in right away. The server's music appears in Music, and plays are reported back to the server (scrobbling).

## DLNA / UPnP servers

DLNA servers (minidlna, a NAS, Windows media sharing) show up by themselves: while the "Add source" window is open they appear under "On this network". Tap the server and "Add and scan": no sign-in. By hand, enter the address of the device description, for example `http://192.168.1.10:8200/rootDesc.xml`. Kinolune reads the server's folder view ("Browse Folders"), so each file reaches the library once.

## M3U playlist

An `.m3u` or `.m3u8` playlist of links to video and music: enter its link or choose the file. The linked files appear in the library under their playlist titles, and groups become folders. Live channels (IPTV) are not shown yet. Links of a playlist from the Internet are not opened when they lead into your home network or to the device itself.

`.strm` files (one link to a video, as in Kodi and Jellyfin) in any source also reach the library and play their link.

## The Sources screen

Settings → Library & sources → **Manage sources**. Each source shows its state ("Online", "Unavailable"), the last scan and these buttons:

- **Browse files** — the source's folders and files. Recognised movies open their page; anything else plays right away. "Move to Personal" and "Not this" are here too (see [Recognition](03-recognition.md) and [Personal](05-personal-and-files.md)).
- **Rescan** — this source only.
- **Check connection** and **Speed test** — the test tells you whether the speed is enough for 4K.
- **Edit** and **Delete**. Deleting removes the source and its titles from the library; the files on the disk or server stay. Copies downloaded from this source to the device are deleted too.

If only "Folder on this device" is available (simplified mode, without the Kinolune core), see [Troubleshooting](12-troubleshooting.md).
