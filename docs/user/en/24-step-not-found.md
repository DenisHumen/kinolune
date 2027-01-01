<!-- SPDX-License-Identifier: MPL-2.0 -->

# Step by step: the app does not see the server

This is for everything that Kinolune looks for at home: a computer with a shared folder, a NAS, Plex, Jellyfin, Emby, a Kinolune server. Go from top to bottom and look at the app after every step: most often one of the first three helps.

## 1. Wake the computer with the films

It has to be on and not asleep. Move its mouse or press a key.

**What appears:** its usual screen, and in a minute the computer in the app.

**If it didn't work.** Falls asleep by itself? Turn sleep off in its power settings.

## 2. Put both devices into one network

The TV or the phone and the computer with the films belong to the same router. A guest Wi-Fi, mobile data and a VPN get in the way: turn them off for now.

![Both devices on one router](../../screenshots/steps/en/home-network.svg)

**What appears:** the same name of the network on both. A cable and the Wi-Fi of one router are one network.

**If it didn't work.** There are two routers or a Wi-Fi repeater at home? Connect both devices to the same one and try again.

## 3. Let Kinolune look around the network

- **iPhone, iPad, Mac:** in the system settings, under Kinolune, allow the local network.
- **Windows:** allow Kinolune on private networks: "Windows Security → Firewall → Allow an app through firewall".

**What appears:** a switch that is on, or a tick next to Kinolune.

**If it didn't work.** On Android and on TVs there is nothing to allow: go on to the next step.

## 4. The films are on Windows? Make the network private

On that computer: "Settings → Network & internet" → your connection → "Private network".

!["Private network" is chosen](../../screenshots/steps/en/win-network.svg)

**What appears:** a mark next to "Private network".

**If it didn't work.** The folder itself may not be shared yet: [films on a Windows computer](16-step-windows-folder.md).

## 5. Find out the address

The address is four numbers, such as `192.168.0.10`. On the computer with the films:

- **Windows:** "Settings → Network & internet" → your connection → "IPv4 address".
- **Mac:** "System Settings → Network" → your connection.
- **Linux:** the command `hostname -I` in the terminal, the first numbers.
- **NAS and everything else:** the list of devices in the settings of the router.

**What appears:** numbers that begin with `192.168.`, `10.` or `172.`. Write them down.

**If it didn't work.** They begin with `169.254.`? The computer got no address from the router: take the cable out and put it back, or connect to the Wi-Fi again.

## 6. Enter the address by hand

"Settings → Library & sources → Add source". A shared folder or a NAS: "Computer or NAS → SMB share (Windows, NAS)". A server: "Media server" and its name; for a Kinolune server the address is with `:8487` at the end.

![The address in the field "Computer or NAS address"](../../screenshots/steps/en/app-address.webp)

**What appears:** the window with the name and the password. Done: from now on the search is not needed.

**If it didn't work.** "The server cannot be reached"? Something in between stops the connection: go on.

## 7. Ask the server itself

For a server with a page of its own. On its computer open the page in the browser: a Kinolune server is at `http://localhost:8487`. Then open it on the phone, with the address from step 5 instead of `localhost`.

![The page of the Kinolune server](../../screenshots/steps/en/web-secure.webp)

**What appears:** the page on both devices. Then the network is fine: update Kinolune and the server, and repeat step 6.

**If it didn't work.** Opens on the computer but not on the phone? The next step is for you. Doesn't open on the computer either? The server is not running: paste its command again, [Docker](21-step-server-docker.md) or [service](22-step-server-service.md).

## 8. Let the home network through the firewall

For a Kinolune server on Linux with ufw on. The command lets in only the home network:

```bash
sudo ufw allow from 192.168.0.0/16 to any port 8487 proto tcp
```

**What appears:** "Rule added", and the page opens on the phone.

**If it didn't work.** "Command not found"? ufw is not installed, so it is not the one in the way. On Windows and Mac look whether an antivirus of another maker has its own firewall, and allow the home network in it.

## 9. Look into the settings of the router

Some routers don't let devices see each other. Look for "AP isolation", "Client isolation" or "Guest network" and turn it off.

**What appears:** the computer in the app, after the router has restarted.

**If it didn't work.** Switch the router off for ten seconds and on again, then repeat step 6.

## It is found, but…

- **Wrong name or password.** On Windows a PIN won't do, on a Mac your name has to be ticked: [Windows](16-step-windows-folder.md), [Mac](17-step-mac-folder.md).
- **No right to the folder (a lock on it).** Press the folder: the server shows one command. Run it in the terminal on the server's computer.
- **The film does not play or stutters.** See ["Troubleshooting"](12-troubleshooting.md).

Nothing helped? [Tell us](12-troubleshooting.md): press "Export diagnostic report" and describe at which step it stopped.
