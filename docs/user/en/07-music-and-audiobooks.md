<!-- SPDX-License-Identifier: MPL-2.0 -->

# Music and audiobooks

## Music

Music from your sources appears in Music by itself. Albums, artists and covers come from the file tags; what is missing (genres, label, artist details, covers) comes from MusicBrainz and the Cover Art Archive.

Music from Plex, Jellyfin, Emby and Subsonic media servers (Navidrome, for example) lands there too. The server's playlists show up in Playlists, but you change them on the server itself.

- **Home** — the album you played last stands large on top with a Play button; below it Recently played, Frequently played, Mixes ("From your favorites", "Mix: <genre>"), Recently added albums, Artists.
- Further in the same row — Playlists, Artists, Albums, Tracks, Genres, Composers, Folders. The filter sign at the top right keeps only Downloaded, Hi-Res or Lossless in the list; tap a filter that is on to take it off.
- **Shuffle all** (the shuffle sign beside the title) — all your music in random order.

Tapping a track plays the whole list from that track. The track menu (long-press, right-click, Shift+F10): Play next, Add to queue, Add to playlist.

### Playlists

- **New playlist** — an empty playlist; add tracks from the track menu.
- **Import M3U** and **Export M3U** (in the playlist's ••• menu) — exchange playlists with other players.
- **New smart playlist** — a playlist built from rules: genre, year, play count, format (for example "Genre contains jazz" and "Format is Lossless"). Choose "All rules" or "Any rule", a sort order and a track limit. New tracks join it by themselves.
- **Download playlist** and **Download album** — copies on the device for network sources and media servers. They play without a connection.

### Mini-player

While music plays, the mini-player is visible in every section. It hides only while a video plays.

- On a phone — a capsule above the bottom tabs. Swipe it up to open the player, down or aside to close it.
- On a computer or tablet — a bar at the bottom: Previous, pause, Next, a seek bar with the time and the file format.
- On a TV — a strip at the bottom: move to it with the remote, OK opens the player, the Play/Pause button pauses.

### Now Playing

Tap the mini-player for Now Playing: cover, seek bar, shuffle, repeat (all / one). The queue sign opens the **Queue** and **History** tabs beside the cover. On a phone, pull the page down to go back. Queue items can be dragged, swiped away or removed with the cross; "Save as playlist" keeps the queue.

Under the title you see the file format, for example "FLAC · 24/96".

**Audio output** opens the system picker for where the sound goes (headphones, a speaker, Bluetooth). The button is there on Android, macOS and Windows; on Linux and iOS pick the output in the system settings.

The queue, position and modes survive a restart; each profile has its own queue. Playing a video pauses the music; after the player you can press "Resume".

On Android music plays in the background with a notification and lock-screen controls, and keeps going even if you swipe the app away from Recents.

### Lyrics

The **Lyrics** button in Now Playing shows the lyrics of the track.

- If the lyrics have line times, the current line is highlighted and the lyrics scroll by themselves. Tap a line (or pick it with the remote) to jump to that point of the song.
- "Full screen lyrics" shows large lyrics without the rest of the player.
- If no lyrics are found anywhere, you see "Lyrics not found".

Where the lyrics come from, in this order:

1. The file's tags.
2. An `.lrc` file next to the track with the same name: `Song.flac` → `Song.lrc`. This works on network folders too.
3. The internet, from LRCLIB. Only the artist, title, album and length of the track are sent. To turn it off: Settings → Music → "Look up lyrics online". Lyrics found online are kept on the device.

### Continue on another device

You can move the music to another device with Kinolune: it carries on from the same track and the same second, with the same queue.

- On the Music screen or in Now Playing pick "Continue on <device>" to send the music there.
- "Take from <device>" does the opposite and brings the music to you.

The devices must be paired (Settings → Devices), and the tracks must be in the other device's library. Pairing is covered in [Devices](10-devices-and-tv.md).

### Music settings

The music settings: Settings → Playback → "More options" → Music.

- **Gapless playback** — live and mixed albums play without gaps between tracks.
- **Volume levelling (ReplayGain)** — per track, per album or automatic.
- **Equalizer** — 10 bands, presets (Flat, Bass boost, Vocal, Rock, Jazz, Classical and more) and Preamp. It is off by default. Each profile has its own equalizer.
- **Look up lyrics online** — see Lyrics above.

### Scrobbling: Last.fm and ListenBrainz

Scrobbling sends what you listen to into your own account. Kinolune sends nothing until you connect a service yourself.

Where: Settings → Playback → "More options" → Scrobbling.

- **Last.fm.** Connect opens a Last.fm page in the browser. Allow Kinolune there and press Done. If Kinolune asks for an API key, create one at `last.fm/api/account/create` and enter its key and shared secret.
- **ListenBrainz.** Paste the user token from `listenbrainz.org/settings`. Listens on ListenBrainz are public.

A track counts once half of it or 4 minutes have played. Tracks shorter than 30 seconds do not count. Without a connection the listens wait and are sent later. Disconnect removes the link to the service.

### Bit-perfect and DSD

**Bit-perfect** means that the sound reaches the DAC exactly as it is in the file. Turn it on in Settings → Playback → "Exclusive output (bit-perfect)": on Windows, macOS and Linux, and on Android 14 or newer with a USB DAC. While music plays, other apps are silent, and the system volume may not work: turn the amplifier down first. On a pause the device is free again. Now Playing says "bit-perfect" when it is so. The equalizer and volume leveling (ReplayGain) change the sound, so the mark goes away with them.

**DSD** files (`.dsf` and `.dff`) play on any device, nothing has to be turned on: Kinolune turns them into ordinary sound at 176.4 kHz. Now Playing says "DSD64 → PCM 176.4 kHz". DSD is often recorded quieter than other music; Kinolune does not make it louder.

If your DAC plays DSD itself (on Windows, macOS and Linux):

1. Connect the DAC over USB and choose it as the sound output of the computer.
2. Settings → Playback: turn on "Exclusive output (bit-perfect)", then "Send DSD straight to the DAC (DoP)" below it.
3. Play a DSD track. The DAC shows DSD, and Now Playing says "DSD64 · DoP · bit-perfect".

- You hear a quiet hiss instead of music: the DAC does not know DoP. Turn the second switch off.
- DSD goes out as ordinary sound when the DAC does not take it, when the volume in Kinolune is not 100%, with the equalizer, and when a file has more than two channels. Now Playing shows which one it is.
- Packed `.dff` files (DST) always play as ordinary sound.

## Audiobooks

The **Books** section appears by itself when the library has audiobooks:

- a folder with the parts of a book (subfolders like `CD1` or "Part 1" belong to the same book);
- a file with chapters (`.m4b`).

Folders named `Author - Title (Narrator)` and series books `Series/02 - Title` are recognised best. Kinolune looks up the description and cover in Open Library when the folder has no cover of its own. If the book is not found with confidence, the page says "We are not sure which book this is…" and nothing from the internet is used.

![Book player](../../screenshots/progress/mus-018/03-book-player-desktop.png)

- **Continue listening** — the last book stands large on top and its button goes straight on. The other books you started are below.
- Book page: author, narrator, series, chapters. "Play", "Continue from 40:00" or "Listen again".
- Book player: chapter navigation, "Back 30 seconds" and "Forward 30 seconds", **Speed** (0.5×–3×: drag the line and listen; remembered), **Sleep timer** (5–60 minutes or "End of chapter"), and the Chapters list.

Your place in a book is saved by itself. A book and music never play at the same time, and audiobooks do not appear in Music.
