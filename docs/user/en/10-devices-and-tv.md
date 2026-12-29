<!-- SPDX-License-Identifier: MPL-2.0 -->

# Devices: sync, TV and remote

## Syncing between devices

Kinolune on your phone, computer and TV can be paired. Paired devices exchange, **over your home network** and without any cloud:

- resume points, Continue Watching and watched marks;
- categories, tags and ratings;
- profiles;
- network sources with "Sync to my devices" turned on (the password only with "Include the password").

Files are not copied: each device reads them from the source.

### A new device: just sign in

If Kinolune is set up on one device and you are signed in there, there is nothing to set up on the new one.

1. On the new device press "I already use Kinolune" on the first screen, or open Settings → Kinolune account, and sign in with the same account.
2. Open Kinolune on the device that is set up already. It asks **"New device: … Is it you?"**.
3. Compare the four pictures: they must be the same on both screens. Press **"Yes, it is me"**.

Sources with their passwords, profiles and history come to the new device by themselves. SMB, WebDAV and Subsonic sources are handed over; add the others there yourself. Each device reads shared folders itself, so a large library does not appear at once.

At home this is free: both devices must be on the same home network. With Kinolune+ they can be anywhere; the new device then asks you, too, whether the pictures are the same.

- **"No, it is not me"**: the device is not let in and cannot ask again. Was it by mistake? Settings → Devices → Not let in: press the device, and it can ask again.
- If the question appears and you are not signing in anywhere, somebody knows your account: press "No, it is not me", change your Google or Apple password and press "Sign out my other devices".
- All your other devices tell you once about each new one. "It is not me" there removes it.
- The question is not shown in a kid profile: open the profile of a grown-up.
- **No other device left?** If you have your own Kinolune server, sign in to it: the library, profiles and history come back. Without a server they cannot be brought back, because the key was only on your devices.

### Sync through the cloud (Kinolune+)

With two devices and Kinolune+, cloud sync goes on by itself, and the app says so on Home. We cannot read this data. The switch is there and in Settings → Kinolune account; once turned off, it stays off.

### When a source was removed on another device

A source you remove disappears from your other devices, too. If a device joined later, Kinolune asks on Home: "Remove here, too" or "Keep". Your films are not deleted.

### Pair two devices with a code

Without an account, or when the devices do not see each other:

Both devices must be on the same network.

![Devices](../../screenshots/0.1/desktop-devices.png)

1. On the first device: Settings → Devices → **Show code**. A QR code and a 6-digit code appear (valid for a few minutes).
2. On the second device: Settings → Devices → type the code into "6-digit code" and press "Connect". On a phone or tablet you can press "Scan QR code" and point the camera at it.
3. Both devices show that they are paired.

The first profile becomes the same on both devices. If it is set up on the device that showed the code (a name, a picture, a PIN or kid limits), it appears on the second one too and replaces a first profile without a PIN there, with its limits. If it is not set up there yet, the profile of the second device stays. If the one on the second device has a PIN, that profile becomes the common one. When both are set up, check the name and the kid limits of the first profile after pairing.

The last step of the setup assistant ("Pair a device") does the same.

"Paired devices" shows which ones are online. "Unpair" removes another device; "Leave" turns sync off on this device (your progress on it stays).

### Syncing through your own server

If you have a Kinolune server, your devices can sync through it. The server is always on, so the phone and the TV do not have to run at the same time.

- A new server set up from the app connects by itself.
- For a server set up earlier: Settings → Server → your server, sign in as the owner and press **Turn on sync**.

Do this on one device. The other paired devices find the server themselves once they are on the same network as it. If the server already syncs other devices, the app says so: pair this device with one of them.

### Continue on another device

- While a film or an episode plays on one device, the progress bar on its card and page moves every second on the others.
- If another device is playing something right now, Home shows "Playing on …" → **Continue on this device**.
- If another device got further while you are watching, Kinolune offers to jump to that time.
- If the same video starts on another device, it pauses here. To turn this off: Settings → Playback → "Pause when another device takes over".

## Using a remote (Android TV, Google TV)

- Top menu: ← / → switch sections, ↓ moves to the content.
- OK opens or presses, Back goes one step back; from a section's start to the menu, from Home — exit.
- **Long-press OK** (or the Menu key) on a card — the card menu: Play, Add to favorites, Edit metadata and more.
- On a movie page the focus starts on Play; "up" from the top row of buttons plays the trailer full screen.
- In the player: OK pauses, ← / → skip, ↓ goes to the buttons, Info shows file details.
- On-screen notices never take the focus: ↑ from the top edge of a page moves to their buttons.

### Typing from your phone

Typing a title with a remote is slow. If a phone with Kinolune is paired with the TV, rest the focus on a search, address or password field — the phone opens an input sheet by itself (or shows a "Type from your phone" notification). Text appears on the TV as you type, and "Done" on the phone runs the search. A password travels encrypted and is not kept on the phone.

![Typing from a phone on a TV (the app is shown in Russian)](../../screenshots/progress/ui-027/01-tv-search-typing.png)

Without a paired phone, OK on a field opens the TV's on-screen keyboard.

### Android TV integration

- Started movies and next episodes appear in the launcher's system "Continue watching" / "Play Next" row. Selecting a card resumes playback. A card you remove there comes back only after you watch that title again.
- Switching profiles switches the row to the new profile's Continue Watching.
- Voice search "find … in Kinolune" opens Search with results.

## Computer: keyboard and mouse

- Tab / Shift+Tab and the arrow keys reach every element, Enter or Space presses, Esc goes back.
- Right-click or Shift+F10 — the item menu.
- F6 — to the buttons of an on-screen notice.
- Kinolune runs as a single copy: starting it again brings the open window to the front.
- "Open With → Kinolune" on a video or audio file plays it, also from a network folder (`\\NAS\Movies`).
- On macOS there is a menu bar: File → Open… ⌘O for a file on disk, File → Sources… ⇧⌘O, File → Search ⌘F, sections ⌘1…⌘7 in the View menu, Playback → Play/Pause ⌘P and more.

### kinolune:// links

Links open Kinolune from a browser, a shortcut or a script:

| Link | Opens |
|---|---|
| `kinolune://search?q=text` | Search with that query |
| `kinolune://item/<id>` | A movie or show page |
| `kinolune://play/<id>` | Playback from the saved position |
| `kinolune://channel/<login>` | A Twitch channel (if Streams is on) |

With App Lock on, the PIN screen comes first.
