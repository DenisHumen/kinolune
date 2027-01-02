<!-- SPDX-License-Identifier: MPL-2.0 -->

# Kinolune OS: a system of its own for your NAS

Kinolune OS is a system for a separate computer that stays on at home: a mini PC, an old laptop, a self-built NAS. It takes the whole disk and turns the computer into a home media server:

- the Kinolune server, which the apps find on their own;
- shared folders for Mac, Windows and Linux (Samba);
- updates that never restart the machine in the middle of a film, and a way back to the previous version;
- an admin page in the browser.

This is an alpha. Install it on a computer with nothing valuable on it: the installer **erases the chosen disk completely**.

Doing this for the first time? There is [a step-by-step guide with pictures](20-step-kinolune-os.md).

If you already have a NAS or a Linux computer, you don't need this system: [your own server in one command](13-server.md) is enough.

## What you need

| What | Minimum |
|---|---|
| Computer | x86-64 (Intel or AMD) with UEFI. Old BIOS-only machines are not supported |
| Memory | 4 GB |
| System disk | 40 GB or more, preferably SSD or NVMe. It will be erased. A second disk is optional: files can live next to the system |
| Network | a cable. Wi-Fi can be turned on later in the admin page, but a server is better on a cable |
| USB stick | 4 GB or more, it will be erased too |

You can leave Secure Boot on: the system boots with it.

The server converts 4K video with Intel graphics (built into the processor). With AMD or NVIDIA graphics the server does not convert video, and the processor does not do it either: a film is sent as it is, and no smaller copies are made. A device that cannot play such a film will not play it. If you need converting, choose a computer with Intel graphics.

## Download the ISO

The image is on the [Kinolune OS page](https://kinolune.com/en/download/os/): press "Download Kinolune OS". The `.iso` file is smaller than 2 GB.

"Checksum, signature and source code" on the same page has the SHA-256 sum and the signature to check the file, a torrent and the source code of the programs inside.

## Write it to a USB stick

- **Mac, Windows, Linux:** [balenaEtcher](https://etcher.balena.io): "Flash from file" → the ISO → the stick → "Flash".
- **Windows:** [Rufus](https://rufus.ie); when it asks for the write mode, choose "DD".
- **Linux:** `sudo dd if=kinolune-os.iso of=/dev/sdX bs=4M status=progress conv=fsync`, where `/dev/sdX` is the stick (check with `lsblk`: a mistake erases another disk).

## Virtual machine

New virtual machines often come with the old BIOS, and Kinolune OS needs UEFI. Turn it on before the first start:

- **Proxmox:** when creating the machine, on the "System" tab choose "BIOS: OVMF (UEFI)" and a storage for "EFI Storage". For an existing machine: "Hardware" → "BIOS" → "OVMF (UEFI)", then "Add" → "EFI Disk".
- **VirtualBox:** "Settings" → "System" → "Enable EFI".

Give the machine 4 GB of memory and a disk of 40 GB or more, and attach the ISO as a CD. Choose a bridged network, or the devices at home will not see the server.

## Installing

1. Plug in the stick and turn the computer on. Open the boot menu (usually F12, F11, F8 or Esc at power-on) and choose the stick marked UEFI.
2. The installer starts. Arrows and Tab move between fields, Enter goes on, Esc goes back.
3. Go through the screens:

| Screen | What to choose |
|---|---|
| Language | Ukrainian, English or Russian |
| Disk | the disk for the system. The installer shows its model, size and what is on it now. It does not offer the USB stick or disks that are too small |
| Layout | the system takes a part of the disk (up to 64 GiB), the rest becomes a storage: films, shared folders, apps. Usually there is nothing to change. If you have other disks for files, turn off "Keep files on this disk too". "Encrypt the disk" is here too ([below](#encrypting-the-disk)) |
| Name | the computer's name on the network, `kinolune` by default. The admin page will then open at `https://kinolune.local` |
| Administrator | a name (`admin` by default) and a password of at least 8 characters. The same password opens the shared folders |
| Network | usually DHCP. A static address if your network needs one |
| Summary | check and confirm by typing the name of the disk that will be erased |

4. Installation takes 5–15 minutes; the screen shows every step and the time left.
5. Afterwards you can save the answer file to the stick: the next installation (on a second computer, say) fills in the screens by itself.
6. Remove the stick and choose "Restart".

### From a phone, without a keyboard

Connect the computer with a cable to the same router as your phone or laptop.

1. Start the computer from the stick, as in step 1 above.
2. The first screen shows an address like `https://192.168.1.57` and a 6-digit PIN under the languages. Open the address on the phone. `https://kinolune-setup.local` works too.
3. The browser warns about the certificate. This is expected: the installer made it itself. Choose "Advanced" → "Proceed".
4. Enter the PIN and go through four steps: disk, name and administrator, network, check. Before installing, type the name of the disk that will be erased.
5. You can lock the phone: the installation runs on the computer. When it is done, remove the stick and choose "Restart".

**No monitor at all.** Take a second USB stick (FAT32 or exFAT) and create a file `kinolune-pin.txt` on it with a PIN you make up: 6 to 12 digits. Plug both sticks in before turning the computer on. Its address is `https://kinolune-setup.local`, or in your router's device list.

After 5 wrong PINs the page locks for a minute. On a network you don't trust, such as a dormitory, install with a keyboard.

### Encrypting the disk

Anyone can read a disk taken out of the server, unless it is encrypted. To prevent that, tick "Encrypt the disk" on the "Disk layout" screen. It needs a TPM 2.0 chip: almost every computer since 2016 has one, and sometimes it has to be turned on in the UEFI settings ("TPM", "Intel PTT" or "AMD fTPM"). There is no password to type at power-on: the computer opens the disk itself.

At the end you get a **recovery key**, 8 groups of letters, and its QR code. You need it when the board fails or the disk moves to another computer. Keep it somewhere other than this server: it is not shown again, and without it the data is gone. Type the last 8 letters to go on.

- After a firmware (BIOS) update the server may ask for the key once, on its own screen. Connect a monitor and a keyboard and type the key with its dashes. If the key is wrong, the screen says so and you can type it again. Next time the server starts by itself.
- You lost the key but the server works: `sudo /usr/libexec/alpha/kinolune-disk-key recovery` in the console makes a new one, and the old one stops working.
- If the whole server is stolen rather than the disk, encryption protects less: this computer opens the disk by itself.
- The disks of storage pools are not encrypted yet. Encryption cannot be turned on in a system that is already installed.

## First sign-in

After it starts, the computer's screen shows a sign-in prompt. You don't need the monitor any more.

1. On another computer or a phone on the same network, open `https://kinolune.local` (or `https://<name>.local` if you changed the name).
2. The browser warns about the certificate once: the system made it itself, not a certificate authority. Continue.
3. Sign in with the administrator's name and password.

If `.local` does not open (this happens on some networks with Windows), use the IP address: it is in the top line of the server's screen, and your router lists it with its devices.

The admin page opens only from your home network.

## Films and shows

The Kinolune server is already running on this system and has no sign-in of its own: the name and the password are the administrator's.

1. On the page `https://kinolune.local` open "Library" → "Add films" and choose the files. Many films are easier to copy from a computer into the shared folder **Media** (below): inside is the folder of your storage, and in it the folder with films. Files outside that folder do not get into the library.
2. Open Kinolune on a TV, phone or computer: it finds the server by itself. Sign in with the same name and password.
   With Kinolune+ it is even simpler: Media library → Devices → Sign in with Google or Sign in with Apple. Open the sign-in page and type the code from the screen. The server then appears by itself on every phone and TV with the same account.

## Shared folders

| Folder | What for | Who sees it |
|---|---|---|
| `Media` | films, shows and music for the Kinolune server | every user of the system |
| `Users/<name>` | a personal folder | only that user |
| `TimeMachine` | Mac backups | turned on in the admin page, a separate one for everyone; one person gets at most a third of the disk, or as much as the copies already take |

Connecting:

- **Mac:** Finder → Go → Connect to Server → `smb://kinolune.local`.
- **Windows:** type `\\kinolune.local` in File Explorer's address bar.
- **Linux:** `smb://kinolune.local` in the file manager.

Use the name and password of a user of the system. The folders don't open without a password; reading `Media` without one can be turned on in the admin page (Shared folders). Windows 11 may then sign in as a guest and not see the other folders: save the name and password on that computer with `cmdkey /add:kinolune.local /user:NAME /pass`.

New users are added in the admin page → Users: each gets their own folder and access to `Media`.

### A folder of your own on any storage

The admin page → Shared folders → Create a shared folder (the page of a storage has the same button). Name it, choose the storage and decide who may read and who may also write: first for everyone, then exceptions for single people. When it is made, the admin page shows the addresses for Windows, Mac and a phone, ready to copy.

- **Trash.** Files deleted over the network stay in the `.trash` folder inside the shared folder for 30 days, a separate one for each person.
- **Previous versions.** On Windows: right-click a file → Properties → Previous Versions. The server makes the versions itself; the schedule is under Backups.
- **Move.** A folder can move to another storage: its address, rights and files stay the same. During the move the files can only be read. Previous versions stay on the old storage.
- **Remove.** The admin page asks what to do with the files: keep them on the server or erase them. Erasing needs the administrator's password. Kept files come back when you create a folder with the same name.

## Disks

**Only one disk.** You have a storage already: the installer made it next to the system. Everything works on it: shared folders, apps, earlier versions, personal folders. It cannot be disconnected or deleted. If the disk breaks, the files are gone, so set up a copy on a USB disk or another NAS: "Backups" in the admin.

The admin page → Disks lists every disk, its health (SMART: temperature, hours on, bad sectors) and its partitions. A data disk can be mounted or unmounted. The admin page never touches the system's own partitions.

### A pool of several disks

Free disks can be joined into a pool: admin page → Disks → Create pool. Choose what matters more and the disks: the wizard shows at once how much space you get and how many disks may fail:

| What matters more | Disks | What you get |
|---|---|---|
| Most space | 1 or more | all the space, no copy: a failed disk loses files |
| Mirror | 2 or more | every file on two disks, half the space |
| Balance | 3 or more | the space of all disks but one; one may fail |
| Safe | 3 or more | two disks may fail, the least space |

The chosen disks are **erased**. Films on the pool appear in the `Media` share, in a folder named after the pool, and the Kinolune server sees them by itself. If a pool disk fails or doesn't show up, the system still starts.

**If a disk fails.** The pool on the Disks page shows "a disk is missing" and a Replace disk button. Connect a new disk at least as big as the old one, press the button, choose it and enter the administrator's password. The files move onto the new disk by themselves, with the progress on the same page; the pool can be used all the while. Take the failed disk out once the pool is "all good" again.

If the server started without one disk of a mirror, files can be watched and copied but not saved or deleted. Replace the disk or, if only its cable was loose, connect it: saving comes back by itself within five minutes.

The system keeps 2 GB of spare room on every disk of a mirror: without it btrfs refuses to replace a disk in a full pool. That is why there is slightly less free space than the size of the disk suggests. If the pool was full before the room was there, you get a notice; delete files you do not need and their old versions, at least 5 GB.

### Change, move or delete a pool

Admin → “Storage” → the pool. Before every action you see how much room there will be, how many disks may fail, how long it takes and what is on the pool.

- **Change.** Add a disk, clear the tick of a disk you want to take out, or choose another protection. The work runs in the background: files can be used, and after a power cut it goes on by itself. Do not take disks out until it is done. “Go back” works while it still can.
- **Rename.** Only the name in the admin changes, the addresses of the folders stay the same.
- **Disconnect.** The files stay on the disks, and you can take the disks out.
- **Connect.** Put the disks into this or another server with Kinolune OS: the pool appears under “Pools found”. On another server its shared folders are closed to everyone at first, so give access again.
- **Delete.** All files are erased. The admin shows what will be lost and asks for the name of the pool and your password.

What is not possible: taking a disk out when the files would not fit on the others; taking a disk out of RAID 5 and 6 or changing their protection (a disk can be added); turning an existing pool into “Balance” (RAID 5). In the last two cases create a new pool and move the folders there.

### Media archive: disks of different sizes

Good for films and music when the disks were bought over the years. The admin page → Storage → Create pool → Media archive. It needs at least two disks. The largest one protects the others, and the room of the others adds up.

- **New files are protected at night.** If a disk fails before that, what was added during the day may be lost. "Protect new files now" does it at once. Keep documents and photos in an ordinary pool.
- **A disk fails.** Only the files that were on it are unavailable. Press "Replace disk" and they come back on the new disk. Until then, delete nothing from the archive.
- **One more disk.** "Add a disk": the room is there at once. The disk cannot be larger than the one that protects the archive.
- **Many files are gone.** The protection stops and asks you. If you deleted them yourself, press "Deleted on purpose".
- **Another computer.** Files lie on the disks whole: any disk of the archive can be read without Kinolune OS, on Linux.

### Notices

The system watches its disks by itself: it checks their health (SMART) every week, verifies all data of the pools once a month and looks at the free space every hour. When a pool disk fails or goes missing, space nearly runs out or a check finds errors, a notice appears on the admin home page (for a missing disk, within a couple of minutes).

The Kinolune app shows these notices at home by itself to those who manage the server: there is nothing to set up. To hear of them away from home, open “System → Notices” and connect your mail or a phone with the [ntfy](https://ntfy.sh) app. There you also choose what to be told about, and quiet hours.

## Updates and going back

The system updates as a whole, like a phone: the new version downloads next to the current one and takes over after a restart. If something goes wrong, the previous version is still on the disk.

In the admin page → Updates:

- **Check**, **Download**, **Install now** or **in the maintenance window**.
- **Channel:** `stable` (default) or `beta` (gets new things earlier).
- **On its own:** `only tell me`, `download` or `install in the maintenance window` (by default at night, 03:00–05:00).
- **Roll back:** return to the previous version. Your files stay. Settings will be as they were before the update: people, passwords, storages and containers added later have to be added again.

The system never restarts on its own while someone is watching on the server, even paused: it waits for the next window.

Before an update the system takes a snapshot of its settings and databases. If you had to roll back after the update, they return to how they were before it, the Kinolune server's library too.

New versions don't reach everyone at once: a small share of systems first, then the rest. If a version turns out to be broken, its rollout is stopped and it won't install, not even with the button.

**If a new version does not work**, the system goes back by itself. After every update it checks that the admin page, the Kinolune server, the shared folders and the network work. If the check fails three boots in a row, the previous version starts, and `/var/lib/alpha/failed-updates` keeps a description of what broke: attach it to a bug report.

If the computer does not start at all, choose the previous entry in the boot menu, then press Roll back in the admin page.

## SSH and advanced mode

SSH is off by default. It turns on by itself if the installation (its answer file) had keys, and you can turn it on or off in the admin page. Sign-in is by key only.

For fine tuning there is Cockpit: admin page → Advanced mode. It is off by default.

### Recovery mode

If the system did not get to its usual screen, it opens the recovery command line by itself. Sign in with the administrator name and password you set while installing. There is no other password, and nobody gets in without it.

To open this mode yourself:

1. Turn the computer on and, while the boot menu is visible (about a second), press the down arrow and then the up arrow: the countdown stops.
2. On the top line press `e`.
3. Find the line that starts with `linux`, press End, type a space and add `systemd.unit=rescue.target`.
4. Press Ctrl+X. This lasts for one start.

What you can do there: `journalctl -xb -p warning` shows what broke; `bootc rollback` and then `systemctl reboot` bring the previous version back; `exit` goes on with the usual start.

The system does not see its disk? Start the computer from the installer stick, open the text menu and choose the command line.

### Forgotten password

If you forgot the password of the only administrator, **do not install the system again**: that erases the files too. Set a new password from the same USB stick:

1. Start the server from the installer stick and choose the language.
2. Press Ctrl+C and choose "Text menu and command line".
3. Type 0 and press Enter.
4. If the disk is encrypted, type the recovery key the installer showed. The dashes may be left out. Without the key no new password can be set.
5. Choose the administrator by number and type the new password twice.

Reboot without the stick and sign in. After the first sign-in the network folders take the new password too. Remember: if the disk is not encrypted, anybody with a USB stick and access to the computer can do the same.

## If something does not work

| What happened | What to do |
|---|---|
| The computer doesn't see the stick | write the ISO again (Rufus in DD mode); allow booting from USB in the UEFI settings |
| The installer says the computer is in the old BIOS mode | the disks are untouched. Power off, turn off CSM (Legacy) in the BIOS settings and start from the stick marked UEFI. For a virtual machine, see "Virtual machine" above |
| The power is back but the server is off | in the settings of the computer (BIOS) set "Restore on AC Power Loss", or a similar name, to "Power On". From then on it starts by itself |
| The installer doesn't offer the disk you want | the Disk screen says at the bottom why a disk isn't offered: too small, it's the boot stick, it's mounted |
| The installer page doesn't open | wait 2 minutes after power-on; use the IP address instead of the name; check the cable and that the phone is not on the guest network |
| `kinolune.local` doesn't open | use the IP address from your router's device list; check that the phone or computer is on the same network, not the guest one |
| Shared folders don't open | check the name and password; in the admin page → Network and access, SMB must be open |
| The app doesn't see the server | open `https://kinolune.local:8487`: if the page opens, add the server by that address in Kinolune on the device |

For the rest see [Troubleshooting](12-troubleshooting.md).

## What the system is based on

Kinolune OS is based on Fedora® Linux: the packages come from there, the rest is ours. The Fedora Project neither provides nor supports this system; ask us. The unmodified Fedora Linux is at [fedoraproject.org](https://fedoraproject.org/). Fedora is a registered trademark of Red Hat, Inc., or its subsidiaries in the United States and other countries.
