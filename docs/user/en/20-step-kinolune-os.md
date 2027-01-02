<!-- SPDX-License-Identifier: MPL-2.0 -->

# Step by step: Kinolune OS on a spare computer

Kinolune OS makes a home server of a spare computer: an old laptop, a mini PC. It is an alpha, and **the disk of that computer will be erased completely**.

**You need:** the spare computer, a network cable, a USB stick of 4 GB or more, and one more computer to write the stick.

## 1. Take a computer you can erase

Everything on its disk will be gone. It needs an Intel or AMD processor and 4 GB of memory. The disk is 40 GB or more.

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

**What appears:** "Kinolune OS" and a list of languages.

**If it didn't work.** No stick in the list? Turn on UEFI in the settings of the computer, also called BIOS (Del or F2 when it starts).

## 6. Choose the language

The arrows move, Enter goes on, Esc goes back. It is so on every page of the installer.

![The first page of the installer](../../screenshots/steps/en/os-language.svg)

**What appears:** "System disk".

**If it didn't work.** No keyboard? The first screen shows an address and a PIN. Open the address on a phone and answer there.

## 7. Choose the disk

The size helps to recognise it. Remember its name, such as `sda`: you will type it later. The next page, "Disk layout", is filled in already: press Enter until it changes.

![The list of disks in the installer](../../screenshots/steps/en/os-disk.svg)

**What appears:** "Computer name". Leave `kinolune` and press Enter.

**If it didn't work.** The disk is not in the list? Under "Not offered" it is written why: too small, for example. It says that Kinolune OS with your files is already on the disk? Installing erases them. If you only forgot the password, [there is no need to install again](14-nas-os.md#forgotten-password).

## 8. Make up a name and a password

You can leave the name `admin`. The password is at least 8 characters, type it twice. Write it down: it opens the folder for the films. On the next page, "Network", just press Enter.

![The page "Administrator"](../../screenshots/steps/en/os-admin.svg)

**What appears:** "Check and confirm".

**If it didn't work.** "The passwords do not match"? Type both once more.

## 9. Confirm

This is the last chance to stop: after it the disk is erased. Type the name of the disk shown on the page and press Enter.

![The name of the disk is typed](../../screenshots/steps/en/os-confirm.svg)

**What appears:** a list of steps and the time that is left: 5–15 minutes.

**If it didn't work.** The name doesn't match? It is written right above the field, without `/dev/`.

## 10. Restart

Choose "Reboot" and take the stick out when the screen goes dark.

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

## Later

- **Updates** come by themselves at night, never while somebody is watching. You can look at them at `https://kinolune.local` → "Updates", with the name and the password from the installer.
- **New films:** put them into the same folder, they show up by themselves.
- **More disks, people, backups:** [the chapter on Kinolune OS](14-nas-os.md).
