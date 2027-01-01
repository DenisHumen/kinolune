<!-- SPDX-License-Identifier: MPL-2.0 -->

# Step by step: a shared folder on Linux

On Linux a server is easier: [one command](21-step-server-docker.md) sets it up, and nothing has to be typed by hand. Take this guide if you want only a shared folder (Samba) without a server.

**You need:** a computer with Ubuntu, Debian, Mint or Fedora and its administrator's password.

## 1. Open the terminal

On the computer with the films press Ctrl+Alt+T.

![An empty terminal](../../screenshots/steps/en/terminal.svg)

**What appears:** a window for commands.

**If it didn't work.** Nothing opened? Find Terminal or Konsole among the apps of the computer.

## 2. Install Samba

Copy the command, press Ctrl+Shift+V in the terminal, then Enter. It asks for your password: the letters stay hidden. To "Continue?" answer Enter.

```bash
sudo apt install samba
```

On Fedora it is `sudo dnf install samba`; there answer `y` and Enter.

**What appears:** many lines, and then `$` again with an empty place for the next command.

**If it didn't work.** "Unable to locate package"? Run `sudo apt update` and repeat.

## 3. Name the folder

The command shares the folder Videos of your home folder, for reading only. The films are elsewhere? Write their folder instead of `$HOME/Videos`, for example `/mnt/disk/films`.

```bash
printf '\n[films]\npath = %s\nread only = yes\n' "$HOME/Videos" | sudo tee -a /etc/samba/smb.conf
```

**What appears:** three lines: `[films]`, `path = …` with your folder, `read only = yes`.

**If it didn't work.** The folder in the line `path` is wrong? Run the command again with the right one: the last one counts.

## 4. Make up a password for the folder

Samba has a password of its own. Type it twice; you will enter it in Kinolune.

```bash
sudo smbpasswd -a "$USER"
```

![The terminal says "Added user anna."](../../screenshots/steps/en/samba-password.svg)

**What appears:** "Added user" and your name.

**If it didn't work.** "Mismatch"? The two passwords differ. Repeat the command.

## 5. Start the sharing

The command starts Samba now and with the computer.

```bash
sudo systemctl enable smbd && sudo systemctl restart smbd
```

On Fedora:

```bash
sudo setsebool -P samba_enable_home_dirs=on samba_export_all_ro=on
sudo firewall-cmd --permanent --add-service=samba && sudo firewall-cmd --reload
sudo systemctl enable smb && sudo systemctl restart smb
```

**What appears:** a line or two about the service, and then `$` again.

**If it didn't work.** A firewall is on (ufw)? Let Samba through: `sudo ufw allow samba`.

## 6. Look up the address

Kinolune may not find a Linux computer by itself, so write its address down.

```bash
hostname -I
```

**What appears:** numbers such as `192.168.0.10`. You need the first ones.

**If it didn't work.** Nothing at all? The computer is not in the network: check the cable or Wi-Fi.

## 7. Enter the address in Kinolune

Open Kinolune on the TV or the phone: "Settings → Library & sources → Add source → Computer or NAS → SMB share (Windows, NAS)". Type the address into "Computer or NAS address" and press "Next".

![The address in the field "Computer or NAS address"](../../screenshots/steps/en/app-address.webp)

**What appears:** the window with the name and the password.

**If it didn't work.** "The server cannot be reached"? Go through ["The app does not see the server"](24-step-not-found.md).

## 8. Sign in

Enter your name on that computer and the password from step 4.

![The window with the name and the password](../../screenshots/steps/en/app-sign-in.webp)

**What appears:** the shared folders, after you press "Connect".

**If it didn't work.** You don't remember the name? The command `whoami` in the terminal shows it. You don't remember the password? Repeat step 4.

## 9. Choose the folder

Open the folder with the films and press "Use this folder".

![The window "Choose the folder"](../../screenshots/steps/en/app-folder.webp)

**What appears:** the films on Home. They show up one after another: Kinolune looks for their names and posters.

**If it didn't work.** The folder is empty? You opened another one: press "Up" and choose again. Films have wrong names? See ["Recognition"](03-recognition.md).

## Done

New films that you put into the folder appear by themselves. To add the same folder on another device, repeat the last steps there, or [connect your devices](10-devices-and-tv.md): they pass it to each other.

Want one library for all devices that does not depend on this computer? Set up a server: [in Docker](21-step-server-docker.md) or [as Kinolune OS](20-step-kinolune-os.md).
