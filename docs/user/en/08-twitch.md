<!-- SPDX-License-Identifier: MPL-2.0 -->

# Twitch

The Streams section shows live streams, videos and clips of Twitch channels. Kinolune is not affiliated with Twitch; channels, videos and streams come from Twitch.

## Turning it on

The section is hidden by default. To turn it on:

1. Open Settings → **Twitch streams**.
2. Turn on **Show Twitch**.

Streams then appears in the menu. For kid profiles and profiles with restrictions it is hidden by default.

## Two versions of Kinolune

Kinolune comes in two versions. What the Streams section can do depends on where you installed it from.

- **GitHub build (full).** Streams and videos play in Kinolune's own player: low latency, rewinding a live stream, chapters from Twitch, chat replay. Only this version has Download, Record and the stream archive.
- **Store build** (once it exists). Streams and videos play in the official Twitch player inside the app. Chat, clips, Browse and live alerts are there; downloads and recording are not.

Kinolune's own player in the full build is switched on by a signed project settings file. If Twitch changes something and the player stops working, that file moves the app to the official Twitch player — no app update needed.

## Without and with signing in

Without signing in you can add channels to Favorites by name: the Search tab → type the name → "Add channel <name>".

Sign in to see who is live, new videos, followed channels and Browse, and to write in chat:

1. "Sign in with Twitch".
2. On your phone, open `twitch.tv/activate` (or scan the QR code) and enter the code shown.
3. The window closes by itself. Kinolune never sees your Twitch password; it keeps only an access key.

After signing in, your Twitch avatar and name appear in the Streams header. If your Kinolune profile has a standard avatar, it becomes the Twitch avatar too; Kinolune never replaces a picture you chose. If you changed your avatar on Twitch, tap your account in the header → "Update name and avatar".

To sign out: tap your account in the header → "Sign out of Twitch".

You cannot follow a channel from Kinolune yet: follow it on the Twitch website and it shows up in the Channels tab.

## What is in the section

- **Home**: Live now, Favorites (channels can be pinned to the top), Continue Watching, New videos, Soon live, Categories of your channels. Live previews refresh each time you open the tab and every 2 minutes while it is on screen.
- **Channels**: favorites and followed channels, a Live / Offline filter, sorting.
- **Browse**: Top categories. Tap a category to see who is streaming in it now, by viewer count. Streams in the app's language are shown first; "All languages" removes the filter. Below are videos of your channels with that category. Browse works only after signing in.
- **Search**: channels and categories. Live channels come first.
- **Channel page**: "Watch live", favorite, live alerts on/off, "Open chat", tabs Videos, Highlights, Clips, Schedule, About.

Subscriber-only videos and a channel's clips open on the Twitch website: Kinolune shows a link and a QR code.

## Player

![A past broadcast: the chapter strip and the Skip to the game button](../../screenshots/progress/twi-027/01-skip-chatting-desktop.png)

**Live.** "Go live" returns to the live picture. "Quality" picks the resolution; "Audio only" turns the picture off to save traffic, and the sound keeps playing in the mini-player.

**Rewinding live (full).** You can rewind a live stream by up to 30 minutes: the bar shows "−N min", ←/→ move by 10 or 30 seconds, End goes back to live. "From the start" opens the recording of the current stream from its very start; when you catch up, the player switches to live by itself.

**Ads.** Twitch ads play as they are and are not blocked. During an ad you see "Ad · 0:15" and seeking does not work.

**Videos.** Speed from 0.5× to 3×, chapters on the bar. If a stream began with chatting (Just Chatting), "Skip to the game" jumps to the start of the first game. In the full build chapters come from Twitch, even if you did not watch the stream live.

**The official Twitch player.** On Windows it runs in WebView2, on Linux in WebKitGTK. Without them Kinolune shows "Open on Twitch" and says what to install. Keys: F — full screen, Space or K — pause, ←/→ — 10 seconds, Esc — leave full screen.

**Chat beside the player.** On a computer or tablet chat is on the right. "Show chat" / "Hide chat" or the C key show and hide it; drag its edge to change the width, which is remembered. In the official player's full screen there is no chat: Twitch's rules do not allow placing anything over their player. Kinolune's own player also has theater mode, with chat over the video.

If the player fails to start, there are "Try again" and "Open in the Twitch player".

## Multiview

On a computer or TV you can watch up to 4 streams at once, on a tablet up to 2. On Home press "Watch several" and pick the streams.

- Layouts: Side by side, 2×2 grid, One big.
- Only one stream has sound. Click another stream (or press OK on the remote) to hear it.
- Phones have no multiview: the screen is too small.

## Clips

The Clip button in the live player clips the last seconds of the stream. On a computer Alt+X does the same; on a TV the button is in the player menu.

The first time, Twitch asks you to let Kinolune make clips. When the clip is done, a "Clip ready" card appears: Watch, Copy link, Share and Open on Twitch (where you can trim the clip and give it a title).

If the channel has turned clips off, the button is disabled and says why. Past broadcasts have no Clip button: Twitch does not let viewers clip videos.

## Chat

Chat can be read without signing in. To write, sign in (with chat permission).

- **Emotes.** Twitch emotes and 7TV, BetterTTV and FFZ emotes show as pictures, animated ones animate. To turn the third-party emotes off: Chat settings → Advanced → "7TV, BetterTTV and FFZ emotes".
- **Typing.** The input suggests names after @ and emotes. Above the input you see when the chat is in slow mode or subscribers-only.
- **Sent.** After you send a message, a bubble with it shows in the corner for a couple of seconds. If Twitch did not accept the message, the bubble shows "!" and the reason.
- **Filters.** Chat settings let you hide bots, highlight your name and chosen words, block users and add word filters.
- **Animation.** "Pause animated emotes" is in the chat header and in Settings → Twitch streams.

On a TV, chat is read-only.

**Chat replay (full).** Past broadcasts replay their chat in step with the video: it redraws when you seek and stops when you pause. If chat runs ahead or behind, shift its delay. If Twitch did not provide the chat, you see "Chat replay unavailable".

## Live alerts

When signed in, turn on live alerts on the page of a favourite channel to get a system notification "<channel> is live". On Android the app asks for notification permission; with the app closed, checks run in the background at most every 15 minutes. Windows has no such notifications yet.

## Downloads and recording (full build only)

- **Download** in a video's player — the whole video or one chapter. Chat and chapters are saved next to it.
- **Record** in the live player and on the page of a live channel — records the stream from now on. While it records you see "Recording 1:23:45 · 2.1 GB" and a Stop button. Recording goes on after you close the player, as long as Kinolune is running.
- When the stream ends, a notification says "Recording of <channel> is ready".
- **Record** on a channel page also sets an automatic recording rule: quality, "Record chat", how many streams or days to keep, categories.
- **Recording on your own server.** With [your own Kinolune server](13-server.md) connected, Record asks where to record. On the server means that it records this and every next stream of the channel by itself, even when your devices are off. Its Twitch sign-in and the list of channels are in Settings → Server → your server → Twitch recordings, or on the server's page in a browser. Finished recordings appear in the server's "Twitch" library.

The first time, Kinolune reminds you that recordings are for personal use only: Twitch's terms do not allow redistributing or re-uploading them.

If the disk fills up, recording stops and what was recorded is kept as is (a `.ts` file).

## The stream archive as a series (full build only)

Everything downloaded and recorded is in Recordings and downloads (a card on the section's Home). Its Library tab arranges streams like a series: streamer → "<game> playthrough" → parts in order.

- Streams of the same game in a row form one playthrough. After a long break a new one starts.
- "Continue · part N" opens the part where you stopped. When a part ends, the next one starts by itself.
- Search by streamer, game, date and title, the All streamers and All games filters, and the Stream calendar.

**Import** adds files downloaded with other tools: TwitchDownloader, yt-dlp and streamlink. Kinolune matches them by video id and picks up chapters and chat.

Settings → Twitch streams → Recordings and downloads — folders, a storage quota and file name templates.

Kid profiles do not see recordings and downloads.
