<!-- SPDX-License-Identifier: MPL-2.0 -->

# Step by step: films on a Mac

You share the folder with the films, and Kinolune on the TV or the phone plays them from there. They stay where they are. Nothing is copied or changed, and no server is needed.

**You need:** the Mac with the films, your password on it, and the TV or the phone in the same home network.

## 1. Turn on File Sharing

On the Mac with the films: "System Settings → General → Sharing → File Sharing".

!["File Sharing" is on](../../screenshots/steps/en/mac-sharing.svg)

**What appears:** the switch next to "File Sharing" is on.

**If it didn't work.** An older Mac has it in "System Preferences → Sharing".

## 2. Add the folder

Press the "i" beside File Sharing, then "+" under "Shared Folders", and choose the folder with the films.

![The folder in the list "Shared Folders" and the button "+"](../../screenshots/steps/en/mac-folder.svg)

**What appears:** the folder in the list "Shared Folders".

**If it didn't work.** The films are on an external disk? Add the folder on that disk, and keep the disk connected.

## 3. Add yourself

In the same window press "Options…" and tick your name under "Windows File Sharing". The Mac asks for your password once.

![Your name is ticked](../../screenshots/steps/en/mac-options.svg)

**What appears:** a tick next to your name. Press "Done".

**If it didn't work.** Don't skip this step: without your name ticked there, the Mac says the password is wrong.

## 4. Keep the computer on

While it is off or asleep, the films on it can't be watched. In "System Settings" type "sleep" into the search field and turn sleep off.

![The computer with the films, the router and the TV in one home network](../../screenshots/steps/en/home-network.svg)

**What appears:** nothing new. The computer just stays awake.

**If it didn't work.** A laptop also sleeps when its lid is closed. Leave it open.

## 5. Find it in Kinolune

Open Kinolune on the TV, a phone or another computer and choose "Settings → Library & sources → Add source".

![The window "Add source": a computer under "On this network"](../../screenshots/steps/en/app-found.webp)

**What appears:** the name of that Mac under "On this network". Press it.

**If it didn't work.** Wait half a minute: the search goes on while the window is open. Still empty? Go through ["The app does not see the server"](24-step-not-found.md), it also shows how to enter the address by hand.

## 6. Sign in

Enter your name and password on that Mac.

![The window with the name and the password](../../screenshots/steps/en/app-sign-in.webp)

**What appears:** the shared folders, after you press "Connect".

**If it didn't work.** "Wrong user name or password"? Go back to step 3. The name can also be the short one: it is the name of your home folder in Finder.

## 7. Choose the folder

Open the folder with the films and press "Use this folder".

![The window "Choose the folder"](../../screenshots/steps/en/app-folder.webp)

**What appears:** the films on Home. They show up one after another: Kinolune looks for their names and posters.

**If it didn't work.** The folder is empty? You opened another one: press "Up" and choose again. Films have wrong names? See ["Recognition"](03-recognition.md).

## Done

New films that you put into the folder appear by themselves. To add the same folder on another device, repeat the last steps there, or [connect your devices](10-devices-and-tv.md): they pass it to each other.

Want one library for all devices that does not depend on this computer? Set up a server: [in Docker](21-step-server-docker.md) or [as Kinolune OS](20-step-kinolune-os.md).
