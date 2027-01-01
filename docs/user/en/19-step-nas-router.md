<!-- SPDX-License-Identifier: MPL-2.0 -->

# Step by step: a NAS or a router with a USB disk

The films lie on a NAS or on a disk in the router, and Kinolune plays them from there. Nothing has to be installed. Take the part that is yours, then go to "In Kinolune".

**You need:** the NAS or the router with a disk, the name and the password for its settings.

## A NAS

### 1. Turn the NAS on

It has to be on the same router as the TV or the phone.

![The devices of one home network](../../screenshots/steps/en/home-network.svg)

**What appears:** its light stops blinking when it is ready.

**If it didn't work.** A NAS may need a few minutes to start. Wait.

### 2. See that SMB is on

That is how a NAS shares folders, and it is usually on already. Look among the file services in its settings.

![SMB is on among the file services](../../screenshots/steps/en/nas-smb.svg)

**What appears:** SMB is marked as on.

**If it didn't work.** It may also be called Samba or Windows sharing.

### 3. Check the right to the folder

In the settings of the folder with the films, the user you will sign in with needs the right to read it.

**What appears:** "Read" or "Read/write" next to the user.

**If it didn't work.** You have only the administrator? He can read everything, sign in with him. Better make a separate user for films later.

## A router with a disk

### 1. Plug the disk into the router

Put the disk or the stick with the films into the USB port of the router.

![The disk, the router and the TV](../../screenshots/steps/en/router-disk.svg)

**What appears:** a light near the USB port or a mention of the disk in the settings of the router.

**If it didn't work.** The router doesn't see the disk? It may have too little power for it: take a disk with its own power supply or a stick. Some routers read only FAT32 or NTFS.

### 2. Open the settings of the router

Type `192.168.0.1` or `192.168.1.1` into the address line of the browser. The right address, the name and the password are on the label of the router.

**What appears:** the page of the router asks for a password.

**If it didn't work.** Doesn't open? Your device must be in the Wi-Fi of this very router, with mobile data and the VPN off.

### 3. Turn on sharing and set a password

Look for "USB", "File sharing" or "Samba". Turn SMB on and make up a name and a password.

![SMB is on, a name and a password are set](../../screenshots/steps/en/router-smb.svg)

**What appears:** SMB is marked as on.

**If it didn't work.** There is no such section? This router can't share a disk. Plug it into a computer: [Windows](16-step-windows-folder.md), [Mac](17-step-mac-folder.md), [Linux](18-step-linux-folder.md).

## In Kinolune

### 1. Find it in Kinolune

Open Kinolune on the TV, a phone or another computer and choose "Settings → Library & sources → Add source".

![The window "Add source": a computer under "On this network"](../../screenshots/steps/en/app-found.webp)

**What appears:** the NAS or the router under "On this network". Press it.

**If it didn't work.** Wait half a minute: the search goes on while the window is open. Still empty? Go through ["The app does not see the server"](24-step-not-found.md), it also shows how to enter the address by hand.

### 2. Sign in

Enter the name and the password of the NAS, or the ones you made up in the router.

![The window with the name and the password](../../screenshots/steps/en/app-sign-in.webp)

**What appears:** the shared folders, after you press "Connect".

**If it didn't work.** An old router may know only the old SMB 1, and Kinolune may not connect to it. Update the router or use its FTP: "Add source → Computer or NAS → FTP".

### 3. Choose the folder

Open the folder with the films and press "Use this folder".

![The window "Choose the folder"](../../screenshots/steps/en/app-folder.webp)

**What appears:** the films on Home. They show up one after another: Kinolune looks for their names and posters.

**If it didn't work.** The folder is empty? You opened another one: press "Up" and choose again. Films have wrong names? See ["Recognition"](03-recognition.md).

## Done

New films that you put into the folder appear by themselves. To add the same folder on another device, repeat the last steps there, or [connect your devices](10-devices-and-tv.md): they pass it to each other.

Does your NAS have Docker? Then the Kinolune server can work on the NAS itself, and the library is one for all devices: [Docker Compose](13-server.md#docker-compose).
