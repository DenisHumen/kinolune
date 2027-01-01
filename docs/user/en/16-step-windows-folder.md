<!-- SPDX-License-Identifier: MPL-2.0 -->

# Step by step: films on a Windows computer

You share the folder with the films, and Kinolune on the TV or the phone plays them from there. They stay where they are. Nothing is copied or changed, and no server is needed.

**You need:** a computer with Windows 10 or 11, its password, and the TV or the phone in the same home network.

## 1. Open the folder's properties

On the computer with the films, right-click their folder and choose "Properties".

![The menu of the folder, "Properties" is the one to press](../../screenshots/steps/en/win-menu.svg)

**What appears:** a small window with tabs at the top.

**If it didn't work.** A whole disk or a library such as "Videos" is shared differently. Choose an ordinary folder inside it.

## 2. Open sharing

On the "Sharing" tab press "Share…".

![The "Sharing" tab with the button "Share…"](../../screenshots/steps/en/win-sharing.svg)

**What appears:** a list of the people who may open the folder. Your name is already in it.

**If it didn't work.** The button is grey? You are inside a library or a cloud folder. Move the films into an ordinary folder, for example `C:\Films`.

## 3. Press "Share"

There is nothing to add to the list. Only people with this computer's password will see the folder.

![Your name in the list and the button "Share"](../../screenshots/steps/en/win-who.svg)

**What appears:** the words that the folder is shared. Close the window with the button "Done".

**If it didn't work.** Windows asks for an administrator? Sign in to Windows as the person who set the computer up and repeat.

## 4. Tell Windows that the network is yours

In "Settings → Network & internet" open your connection and choose "Private network". Windows may hide the computer in a public network.

!["Private network" is chosen](../../screenshots/steps/en/win-network.svg)

**What appears:** a mark next to "Private network".

**If it didn't work.** No such choice? Open "Wi-Fi" or "Ethernet" first and press the name of your network.

## 5. Keep the computer on

While it is off or asleep, the films on it can't be watched. In "Settings → System → Power" turn sleep off.

![The computer with the films, the router and the TV in one home network](../../screenshots/steps/en/home-network.svg)

**What appears:** nothing new. The computer just stays awake.

**If it didn't work.** A laptop also sleeps when its lid is closed. Leave it open.

## 6. Find it in Kinolune

Open Kinolune on the TV, a phone or another computer and choose "Settings → Library & sources → Add source".

![The window "Add source": a computer under "On this network"](../../screenshots/steps/en/app-found.webp)

**What appears:** the name of that computer under "On this network". Press it.

**If it didn't work.** Wait half a minute: the search goes on while the window is open. Still empty? Go through ["The app does not see the server"](24-step-not-found.md), it also shows how to enter the address by hand.

## 7. Sign in

Enter the name and the password of that computer. Its PIN won't do.

![The window with the name and the password](../../screenshots/steps/en/app-sign-in.webp)

**What appears:** the shared folders, after you press "Connect".

**If it didn't work.** "Wrong user name or password"? If you sign in to Windows with an e-mail, the name is that e-mail and the password is the one of the Microsoft account, not the PIN. An account without a password can't be used: set one first.

## 8. Choose the folder

Open the folder with the films and press "Use this folder".

![The window "Choose the folder"](../../screenshots/steps/en/app-folder.webp)

**What appears:** the films on Home. They show up one after another: Kinolune looks for their names and posters.

**If it didn't work.** The folder is empty? You opened another one: press "Up" and choose again. Films have wrong names? See ["Recognition"](03-recognition.md).

## Done

New films that you put into the folder appear by themselves. To add the same folder on another device, repeat the last steps there, or [connect your devices](10-devices-and-tv.md): they pass it to each other.

Want one library for all devices that does not depend on this computer? Set up a server: [in Docker](21-step-server-docker.md) or [as Kinolune OS](20-step-kinolune-os.md).
