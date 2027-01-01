<!-- SPDX-License-Identifier: MPL-2.0 -->

# Step by step: Plex, Jellyfin or Emby

You have a server already, a new one is not needed. Sign in to it in Kinolune, and its films and the places where you stopped come along.

**You need:** a working Plex, Jellyfin or Emby and your sign-in to it.

## 1. Turn your server on

Plex, Jellyfin or Emby has to be running on its computer.

**What appears:** its page opens in the browser of that computer, as usual.

**If it didn't work.** Doesn't open? Restart that computer. Kinolune can only show what the server gives it.

## 2. Stay in the same network

Connect the TV or the phone to the router that the server is connected to.

![The server, the router and the TV in one network](../../screenshots/steps/en/home-network.svg)

**What appears:** the same name of the network on both devices.

**If it didn't work.** Wi-Fi and cable of one router are one network. A guest Wi-Fi and a VPN are not.

## 3. Find it in Kinolune

Open Kinolune on the TV, a phone or another computer and choose "Settings → Library & sources → Add source".

![The window "Add source": a computer under "On this network"](../../screenshots/steps/en/app-found.webp)

**What appears:** the name of your server under "On this network". Press it.

**If it didn't work.** Press "Media server", choose yours and type its address as in the browser: for Jellyfin and Emby usually `http://192.168.0.10:8096` with your numbers. Plex needs no address.

## 4. Sign in as usual

**Jellyfin and Emby:** your name and password on the server, then "Sign in". **Plex:** Kinolune shows a code; open `plex.tv/link` on a phone or computer and enter it there.

![The sign-in to a Jellyfin server](../../screenshots/steps/en/app-media-server.webp)

**What appears:** your films and shows on Home.

**If it didn't work.** Jellyfin without a password at hand: choose "Quick Connect". Emby Connect doesn't work, you need a user of the server itself. Plex says the code has expired? Press "New code".

## Done

On Jellyfin and Emby, what you watch in Kinolune is marked on the server too. More: ["Sources"](02-sources.md#jellyfin-and-emby).
