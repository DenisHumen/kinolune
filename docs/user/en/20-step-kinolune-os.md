<!-- SPDX-License-Identifier: MPL-2.0 -->

# Step by step: Kinolune OS on a spare computer

Kinolune OS makes a home server of a spare computer: an old laptop, a mini PC. It is an alpha, and **the disk of that computer will be erased completely**.

**You need:** the spare computer, a network cable, a USB stick of 4 GB or more, and one more computer to write the stick.

## 1. Take a computer you can erase

Everything on its disk will be gone. It needs an Intel or AMD processor and 4 GB of memory. The disk is 40 GB or more.

**Kinolune OS is there already, but you forgot the password?** Do not install it again: that erases the films and the files. A new password takes a couple of minutes and everything stays: ["Forgot the password"](#forgot-the-password).

**What appears:** nothing yet. Copy what you need from that computer now.

**If it didn't work.** No such computer? One with Linux does too, and nothing is erased there: [the server in Docker](21-step-server-docker.md).

## 2. Download Kinolune OS

On the other computer open [kinolune.com/en/download/os](https://kinolune.com/en/download/os/) and press "Download Kinolune OS".

**What appears:** a file that ends with `.iso` in the folder of downloads. It is smaller than 2 GB.

**If it didn't work.** The download broke off? Start it again, or take the torrent on the same page.

## 3. Open the program that writes the stick

The free [balenaEtcher](https://etcher.balena.io) works the same on Windows, macOS and Linux. Download it, open it and plug the USB stick in.

- **Windows:** run the installer and agree to its questions.
- **macOS:** open the `.dmg` and drag the program to Applications.
- **Linux:** unpack the `.zip` and start the file `balena-etcher` from it.

**What appears:** a window with three buttons in a row.

**If it didn't work.** The program doesn't start? On Windows take [Rufus](https://rufus.ie) and choose "DD" when it asks for the mode. On Linux there is a command: ["Write it to a USB stick"](14-nas-os.md#write-it-to-a-usb-stick).

## 4. Write the system to a USB stick

"Flash from file": the downloaded `.iso`. "Select target": your stick, and look at its size. Then "Flash!". Everything on the stick will be erased.

![The three buttons one after another](../../screenshots/steps/en/etcher.svg)

**What appears:** "Flash Complete!" in 5–15 minutes. On the way the computer may ask for your password.

**If it didn't work.** Windows offers to format the stick? Press "Cancel": it doesn't know this system, the stick is fine. Copying the file to the stick is not enough: the computer won't start from it.

## 5. Start from the stick

Connect the spare computer to the router with a cable. Put the stick in, switch on and press F12, F11, F8 or Esc at once, again and again. Choose the stick.

![The list of disks, the stick with the mark UEFI](../../screenshots/steps/en/boot-menu.svg)

**What appears:** first a menu for a few seconds, "Install Kinolune OS". Press nothing: the installer starts by itself. Then "Kinolune OS" and a list of languages.

**If it didn't work.** No stick in the list? Turn on UEFI in the settings of the computer, also called BIOS (Del or F2 when it starts).

## 6. Choose the language

The arrows move, Enter goes on, Esc goes back. It is so on every page of the installer.

![The first page of the installer](../../screenshots/steps/en/os-language.svg)

**What appears:** "System disk".

**If it didn't work.** No keyboard? The first screen shows an address and a PIN. Open the address on a phone and answer there.

## 7. Choose the disk

The size helps to recognise it. Remember its name, such as `sda`: you will type it later. The next page, "Disk layout", is filled in already: press Enter until it changes.

This page may have the line "Encrypt the disk". If you are not sure, leave it off: films and shared folders do not need it. What it is for and what to do with the key: ["If you encrypted the disk"](#if-you-encrypted-the-disk).

![The list of disks in the installer](../../screenshots/steps/en/os-disk.svg)

**What appears:** "Computer name". Leave `kinolune` and press Enter.

**If it didn't work.** The disk is not in the list? Under "Not offered" it is written why: too small, for example. Below the list it says "Kinolune OS is already here, with your files"? Going on with the installation erases them all. To stop, press Ctrl+C: nothing is written to the disk before step 9.

## 8. Make up a name and a password

You can leave the name `admin`. The password is at least 8 characters, type it twice. Write it down on paper: it opens both the page of the server and the folder for the films, and the server cannot remind you of it. On the next page, "Network", just press Enter.

![The page "Administrator"](../../screenshots/steps/en/os-admin.svg)

**What appears:** "Check and confirm".

**If it didn't work.** "The passwords do not match"? Type both once more.

## 9. Confirm

This is the last chance to stop: after it the disk is erased. Type the name of the disk shown on the page and press Enter.

![The name of the disk is typed](../../screenshots/steps/en/os-confirm.svg)

**What appears:** a list of steps and the time that is left: 5–15 minutes.

If you chose "Encrypt the disk", "Recovery key of the disk" appears at the end. Write it down at once: it is not shown a second time.

**If it didn't work.** The name doesn't match? It is written right above the field, without `/dev/`. The power went out in the middle? Start from the stick again and go through steps 6–9 once more.

## 10. Restart

Choose "Reboot" and take the stick out when the screen goes dark. Do not erase the stick: it helps if you forget the password.

![The last page of the installer](../../screenshots/steps/en/os-done.svg)

**What appears:** “Server management” on the server's screen. You don't need the monitor any more. The screen goes dark after 10 minutes and any key brings it back; the server keeps working.

**If it didn't work.** The installer again? The stick is still in. Take it out and switch the computer off and on.

## 11. Open the page of the server

On your usual computer in the same network open `https://kinolune.local` in the browser. The browser warns once: the certificate is your server's own, so go on. Type the name and the password from the installer and press "Sign in".

![The sign-in page of Kinolune OS](../../screenshots/steps/en/os-login.webp)

**What appears:** the page of your server with the button "Start setup". The storage for your files is ready: the installer has made it.

**If it didn't work.** Doesn't open? Check the cable, or type the numbers from the top line of the server's screen instead of `kinolune.local`.

## 12. Add the films

Press "Start setup", then "Choose files" on the page "Where are your films?".

![The page "Where are your films?"](../../screenshots/steps/en/os-films.webp)

**What appears:** "The films are here". The server finds the titles, covers and descriptions by itself.

**If it didn't work.** A lot of films? Open the folder at the address from the same page on your computer and copy them there, with the same name and password. Films outside this folder do not get into the library.

## 13. Make a folder for your files

It is for photos, documents and everything you share at home. Press "Create a shared folder" and give it a name. Not needed? Press "Skip".

**What appears:** "There is a shared folder". A computer opens it at the same address as the films.

**If it didn't work.** You can make a folder later too: "Create" at the top of the page.

## 14. Open Kinolune on the TV or the phone

It finds the server by itself. Sign in with the same name and password. On a phone you can point the camera at the QR code from the page "Watch on a phone and a TV".

![The page with the QR code for the phone](../../screenshots/steps/en/os-phone.webp)

**What appears:** your films on Home.

**If it didn't work.** The server isn't there? Go through ["The app does not see the server"](24-step-not-found.md).

## Forgot the password

There is no need to install the system again. The films, folders and settings stay where they are.

**Is there a second administrator?** They open "People" on the page of the server, choose your name and press "Change password". So it is better to add a second administrator right away.

**No?** You need the stick you installed the system from, a monitor and a keyboard.

1. Put the stick into the server and start from it, as in [step 5](#5-start-from-the-stick).
2. Choose the language first and press Enter: the menu that follows is in this language too. Nothing is written to the disk yet.
3. Press Ctrl+C. At the question "Leave the installer?" choose "Text menu and command line".
4. Press `0`, then Enter: "Forgot the password of the installed system? Set a new one".
5. If the disk is encrypted, the menu asks for the recovery key, 64 letters. Without encryption there is no such question.
6. Type the number of your name, then the new password, at least 8 characters, twice. Nothing shows on the screen while you type the password, and that is right.
7. Press Enter to go back to the menu, then `7` and Enter: the server reboots. Take the stick out when the screen goes dark.
8. Open `https://kinolune.local` and sign in once with the new password.

**Network folders** (the films and the shared folders on your computer) want the old password until you sign in, and the new one after it. Your computer may have remembered the old one: when it asks for the password of the folder, type the new one.

**If it didn't work.** "The disk could not be opened"? Check the recovery key. "No installed Kinolune OS was found"? The server started from the stick but does not see the disk with the system: check that this is the right computer.

## If you encrypted the disk

Encryption protects from one thing: when the disk is taken out of the server and carried away, nobody can read it. It does not help against a broken disk or a forgotten password. It can be turned on only while installing, on the page "Disk layout", and only if the computer has a TPM 2.0 chip.

- **Nothing changes on an ordinary day.** The server starts by itself and does not ask for the key.
- **The recovery key is shown once,** at the end of the installation: 8 groups of 8 letters and, if the screen allows it, a QR code. Write it down on paper or take a picture of the QR code with your phone, then type the last 8 letters. Do not keep the key on this server.
- **When you need it:** the disk goes into another computer, the board breaks, the BIOS is updated, or you forget the password. Then connect a monitor and a keyboard to the server and type the key with its dashes.
- **Without the key the files cannot be brought back.** Neither we nor the server know it. Lost it while the server still works? Make a new one: ["Encrypting the disk"](14-nas-os.md#encrypting-the-disk).

## If you install again

Installing onto the same disk always starts from nothing: the system, films, shared folders, apps and passwords are erased. You cannot keep the files and renew only the system this way, and you don't need to: updates come by themselves.

- **Forgot the password:** [set a new one](#forgot-the-password) without erasing anything.
- **The server works badly after an update:** "Updates" on the page of the server → "Roll back".
- **You still want to install again:** first copy everything you need to another disk. The installer does not touch the other disks of this computer.

## Later

- **Updates** come by themselves at night, never while somebody is watching. You can look at them at `https://kinolune.local` → "Updates", with the name and the password from the installer.
- **New films:** put them into the same folder, they show up by themselves.
- **More disks, people, backups:** [the chapter on Kinolune OS](14-nas-os.md).
