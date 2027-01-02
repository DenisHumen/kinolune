<!-- SPDX-License-Identifier: MPL-2.0 -->

# Your own Kinolune server in one command

The Kinolune server is a program for an always-on computer, mini PC or NAS. It keeps your library and serves it to the Kinolune apps on your home network. It runs in your home, with no cloud and no sign-up. Your own server on your home network is free.

Doing this for the first time? There are step-by-step guides with pictures: [in Docker](21-step-server-docker.md) and [as a Linux service](22-step-server-service.md).

You do not need a server: Kinolune can read files straight from folders and NAS shares (see [Sources](02-sources.md)). A server gives all your devices one shared library, so each device does not scan it again.

## Films on Windows, a Mac or a NAS: no server needed

The app shows all of this step by step: on the first start, or under "Add a source", press **"Films on another computer?"** and choose where they are. At the end Kinolune looks for the computer on the network and offers to add it.

- **Windows.** Right-click the folder with the films → Properties → Sharing → Share… → Share. In the app, sign in with the name and the password of that computer; its PIN will not do. Cannot see the computer? Settings → Network & internet → your connection → Private network.
- **Mac.** System Settings → General → Sharing → File Sharing. Press the "i", add the folder with the films, and in Options… tick your name under Windows File Sharing: without it the Mac refuses the password.
- **NAS.** SMB has to be on among the file services in its settings; it usually is. Sign in with the name and the password of the NAS.
- **Plex, Jellyfin, Emby.** Turn your server on, choose it in Kinolune and sign in as usual.

While the computer is off or asleep, its films cannot be watched. Both devices have to be on the same network: a guest Wi-Fi and a VPN get in the way. For Linux there is the command below, for a separate computer [Kinolune OS](14-nas-os.md).

## Install in one command

Works on Linux (Debian 12+, Ubuntu 22.04+, Fedora, Arch and relatives) and on a Mac with [Docker Desktop](https://www.docker.com/products/docker-desktop/). Open a terminal on the computer that holds your films and paste:

```bash
curl -fsSL https://kinolune.com/install.sh | sh -s -- --docker
```

Without Docker, as a Linux system service:

```bash
curl -fsSL https://kinolune.com/install.sh | sh -s -- --service
```

Not sure which one? Take the first. If Docker is missing, it installs that too, from Docker's own repository and with your consent.

1. The script says what it will do and asks. Press Enter.
2. It prints an address, a QR code and a setup code. Open `http://localhost:8487` on the same computer, or the second address on another device. Another device shows a browser warning once; the page tells you what to press.
3. On the page: create your name and password, choose the folders with films, point your phone at the QR code.
4. On a TV or computer open Kinolune: it finds the server by itself. Sign in with the same name and password.

You do not need the browser page: the app does the same. Open Kinolune in the same network and press “Set up” at the server it found. On one page enter the code, a name and a password, choose the folder with your films and press “Save”. There is nothing else to set up.

The server only reads your films, and only your home network can connect to it directly; with Kinolune+ your devices also reach it through our relay, which [you can switch off](#when-you-are-away-from-home) (on a Mac with Docker Desktop see [below](#windows-and-macos)). On a computer with an address on the internet, such as a rented server, the script tells you how to open the page.

Run the command in a script, with nobody to answer? End it with ` --yes`, otherwise a first install stops at the question.

| I want to | Command or place |
|---|---|
| change folders, add a person | open the server's page again |
| let the server see only one folder | end the command with ` --media /path/to/films` |
| let an installed server show every folder | end the command with ` --whole-computer` |
| update | the same command again; if the new version does not start, the old one comes back with its data |
| remove, keep the library | the same command, ending with ` --uninstall` |
| remove everything | the same command, ending with ` --uninstall --purge` |

If something is wrong, the script says what: Docker is not running, the port is taken, a folder is missing.

## Which folders the server sees

A new server shows you the folders of its computer, up to the root of the disk. You choose yours in the app or on the page; nothing has to be set up on the server itself.

- **It reads what other users of that computer may read, and changes nothing.** Your home folder is often closed to others (Fedora does that). The script says so before it starts and gives the server a pass to that folder, one line in its list of rights.
- **Private things stay closed.** `.ssh`, `.gnupg`, browser profiles and files marked "only me" cannot be read by the server. Hidden and system folders are not shown and cannot be chosen. A password in an ordinary file with ordinary rights can be read, as by any other user of the computer.
- **A lock next to a folder** means that the server is not allowed to read it. Tap it: the app shows one command. Run it in a terminal on the server's computer and try again. The same command appears at a library whose folder was closed later, and at a film marked "only me".
- **A disk with FAT, exFAT or NTFS and a network folder** know no rights for a single server. If they are closed, connect them so that others may read them: for a disk that is the mount option `umask=022`. Network folders opened in the file manager are not seen by the server at all (they are in `/run/user`): connect them in `/mnt` through `/etc/fstab`.
- **Number 10001 is taken?** The server in Docker works under this number. If it belongs to another user of your computer, the script does not open closed folders and offers ` --service`.
- **A disk that you plug in later** shows up by itself. On systems with an old kernel (before Linux 6.2) restart the server first; the script says when that is needed.
- **You do not want that?** End the command with ` --media /path/to/films`: the server gets only the folders that you name.
- **Your folder is not in the list?** A new folder right in `/` appears after you run the command again. (If you delete such a folder, Docker makes an empty one in its place after a restart.) A folder inside `/var` or another system folder: ` --whole-computer --media /var/films`.
- **Installed earlier?** An update does not show the server more than before. It asks first, or you end the command with ` --whole-computer`.
- **` --uninstall`** takes the pass to your home folder back; the rights on it are as they were.

The rest of this page is for those who want the details.

## How to put a film on the server

Sign in to the app as the owner of the server.

- **On a phone:** in an empty library press “Add movies” on Home. If there are films already, open “Downloads → Add to library”. Or pick a video in another app and press “Share → Kinolune”.
- **On a computer:** drop the file or folder onto the Kinolune window.

Lost the connection? The upload goes on from the same place. A file of the same name is not lost: the new one gets “(2)”. Only the owner can delete and add films.

## When you are away from home

- **At home** the app talks to the server directly. Our servers take no part in it.
- **Away with Kinolune+** the app goes through our relay by itself, there is nothing to set up. Open Kinolune at home once, near the server: that is how the server learns of the subscription. We have not switched the relay on for everybody yet; until it runs, the app works at home as usual.
- **Without Kinolune+** neither the app nor the server contacts our relay. When Kinolune+ ends, the app tells the server as soon as it is near it; if the app is not opened there, the server may keep its connection to the relay for up to 30 days. At home it asks nothing. When you want to watch a film from the server away from home, it says what that needs. The free ways stay: Tailscale, a relay of your own or an address of your own — [how to set them up](#free-access-away-from-home).
- **Switch it off** in the same “More options”. On the server itself, for everybody, access goes off when the app where the owner signed in with the password is near it; until then “More options” says that the server can still be reached. What is off does not come back by itself, not after an update either. What the server's settings file (section `[remote]`) or `ALPHA_MEDIA_REMOTE` says goes before the app.
- The film travels encrypted: we do not see what you watch. We count the amount of traffic and, like any server, see the IP address.

On your other devices of the same device family the server appears by itself. They sign in with their own key, without the password, as your account: they see the whole library but cannot manage the server. That includes a child's tablet; if it should not show everything, make a separate account on the server and sign in with it on the tablet. Whether devices get in without the password is up to you: when you set the server up, when you sign in with the password, and in “More options”.

**Lost a device?** First remove it in “Devices”, then change the password of the server. A new password shuts every device out, and the app asks whether to let them in again.

## Docker

- **Docker installed by the script** starts with the computer and works through `sudo`. The script does not add you to the `docker` group, because that gives all the rights of root. To work without `sudo`: `sudo usermod -aG docker $USER`, then sign in again. Removing the server leaves Docker in place.
- **Where it cannot work:** WSL (Linux inside Windows), rootless Docker and Docker from snap. On Synology, QNAP and Unraid turn Docker on in the system first. The script tells you what to do.

## Linux: the system service

For Debian, Ubuntu, Fedora, Arch and related systems with systemd, on x86_64 and ARM64 (Raspberry Pi 4/5).

```bash
curl -fsSL https://kinolune.com/install.sh | sh -s -- --service
```

The script installs what it needs and creates the system user `kinolune-server`, the data folder `/var/lib/kinolune-server` and a service that starts when the computer boots. At the end it prints the server address, the setup code and "Open Kinolune on your phone or TV: the server will be found automatically."

- **Setup code.** While the server has no owner, the script prints a one-time code like `ABCD-EFGH-JKLM-NPQR`. The app asks for it when you add the server; the first account becomes the owner. To show it again: `sudo cat /var/lib/kinolune-server/setup-code.txt`.
- **Access to your films** works [as described above](#which-folders-the-server-sees). The user of the server is `kinolune-server`, so the pass is `sudo setfacl -m u:kinolune-server:rx /home/you`. If you want the service to write somewhere (recordings), name the folder in `[[storage.targets]]` of its settings and in `ReadWritePaths`.
- **Home network only.** The server accepts connections only from your home network (addresses like 192.168.x.x or 10.x.x.x). If firewalld or ufw is on, the script opens port 8487 and mDNS for the home network only. The server cannot be reached directly from the internet; with Kinolune+ your devices reach it through our relay.
- **Update:** run the same command again. Your library and settings are kept. If the power went out during an update, run the command once more: it keeps what the server has saved since then.
- **Update by itself, at night:** end the command with ` --nightly on` (Linux with systemd). Between 3 and 5 o'clock, when nobody is watching, the server installs the next version if it carries our signature, and goes back to the old one if the new one does not start. ` --nightly off` turns it off.
- **After a failed update** the files of the version that did not start stay in the data folder, in `.failed-update-<date>`: the last two or three. You can delete them.
- **Remove:** the same command, ending with ` --uninstall`. Your library and settings stay in `/var/lib/kinolune-server` and `/etc/kinolune-server`. If you install the server again, they come back. To delete them as well, end the command with ` --uninstall --purge`. If a disk or another folder is connected inside these folders, nothing is deleted: the script names it.
- **Video on the graphics card:** [its own section](#video-on-the-graphics-card).
- **Log:** `journalctl -u kinolune-server -f`. **Settings:** `/etc/kinolune-server/env`. After you edit it, run `sudo systemctl restart kinolune-server`.
- **Secrets key.** The server's keys (sign-in signing, device family keys) are encrypted with `/etc/kinolune-server/secrets.key`, which only root and the server service can read. It is kept apart from the data: a copy of `/var/lib/kinolune-server` without it opens nothing. Keep a copy of the key apart from your data backups: without it, devices have to be connected to the server again.

Authenticity: the script checks the download against the release's `SHA256SUMS`. If [cosign](https://docs.sigstore.dev/) is installed, it also checks the signature of `SHA256SUMS` and installs nothing without it. Without cosign the script says that the signature was not checked.

## Docker Compose

For any Linux with Docker, NAS devices included (Synology, QNAP, Unraid, TrueNAS) with Container Manager or Portainer.

```bash
mkdir kinolune-server && cd kinolune-server
curl -fsSLO https://raw.githubusercontent.com/DenisHumen/kinolune/main/packaging/server/docker/compose.yaml
docker compose up -d
```

There is nothing to edit. The server sees the home folders, `/mnt`, `/media` and `/srv` by their real names and only reads them. Open `http://<address of the computer>:8487`, enter the code and choose the folders with your films on the page. The code:

```bash
docker compose exec kinolune-server cat /var/lib/kinolune-server/setup-code.txt
```

Everything else is optional. Rows that say "file" are changed in `compose.yaml`, the others can go into a `.env` file next to it:

| What | How |
|---|---|
| Show the server one folder instead of the home folders | `KINOLUNE_MEDIA=/volume1/video` (also for a folder outside the list, as on a NAS) |
| One more folder | file: a line `- /data/films:/data/films:ro` in `volumes` and `:/data/films` at the end of `ALPHA_MEDIA_ROOTS` |
| Fewer folders | file: delete the lines `/mnt`, `/media`, `/srv` in both places |
| Let it change files (Twitch recordings) | file: remove `:ro` from that folder and give user 10001 the rights to it |
| Library and settings in a folder of your own | file: `- ./kinolune-data:/var/lib/kinolune-server`, and `sudo chown 10001:10001 kinolune-data` before the start |
| Another port | file: `ALPHA_MEDIA_LISTEN: 0.0.0.0:9000` |
| Graphics card | file: the block `devices` (Intel, AMD) or `deploy` (NVIDIA) |
| Another version of the server | `KINOLUNE_IMAGE=ghcr.io/denishumen/kinolune-server:<version>` |

- **A folder with a lock** is closed to the server: press it and the page shows one command ([more](#which-folders-the-server-sees)). This is common for a home folder.
- **Plugged in a new disk?** Run `docker compose restart`.
- **Was your file an older one, with the folder `/media`?** Download the new one and run `docker compose up -d`. The libraries move to the real names of the folders by themselves, nothing is scanned again, and your places in the films stay.

The key that encrypts the server's keys (sign-in signing, device family keys) is made by the server on its first start in a volume of its own, `kinolune-keys`, not in the data volume: a stolen or copied backup of the data volume opens nothing. Keep a copy of the key apart from the backups of the data:

```bash
docker compose cp kinolune-server:/var/lib/kinolune-keys/secrets.key ./kinolune-secrets.key
```

If the key is lost, your devices have to be connected to the server again. If your backup takes all Docker volumes at once, keep the key as a file of your own (a Docker secret): see `packaging/server/README.md`.

- The server uses the host network (`network_mode: host`) so that the apps can find it by themselves.
- **Update:** `docker compose pull && docker compose up -d`, or the install command with ` --docker` at the end: it copies the data first, changes the number of the version in your `compose.yaml` and puts everything back if the new version does not start. With ` --nightly on` it happens by itself at night. `docker compose pull` alone makes no copy, and an older version cannot open the data of a newer one: copy the data folder first. **Log:** `docker compose logs -f`.
- **Setup code.** On the first start the server writes to the log (`docker compose logs kinolune-server`) that the code is in `/var/lib/kinolune-server/setup-code.txt`. To show it: `docker compose exec kinolune-server cat /var/lib/kinolune-server/setup-code.txt`. The app asks for it when you add the server.
- Intel or AMD graphics card: remove the `#` from the `devices` block in `compose.yaml` ([more](#video-on-the-graphics-card)).
- **Set up earlier, without a key?** Download the new `compose.yaml` and run `docker compose up -d`. The server makes the key, re-encrypts its secrets with it and deletes the old key from the data volume.

## Settings file

The server's page is enough for most people. The file is needed for the sections below.

- **Linux service:** create `/etc/kinolune-server/server.toml` and connect it once:

  ```bash
  echo 'ALPHA_MEDIA_CONFIG=/etc/kinolune-server/server.toml' | sudo tee -a /etc/kinolune-server/env
  sudo systemctl restart kinolune-server
  ```

- **Docker Compose:** put `server.toml` next to `compose.yaml`, add `ALPHA_MEDIA_CONFIG: /etc/kinolune/server.toml` to `environment` and `- ./server.toml:/etc/kinolune/server.toml:ro` to `volumes`, then run `docker compose up -d`.
- **Docker with the one command:** the file cannot be connected. If you need it, install the server with Compose or as a service.

Restart the server after every change: `sudo systemctl restart kinolune-server` or `docker compose restart`. If the file has a mistake, the server does not start and its log says what is wrong.

## Video on the graphics card

The server usually sends a film as it is and needs no graphics card. The card helps when a film has to be converted while you watch: the device cannot play it, you are away from home, or you are preparing a smaller copy to download. All of this works without a card too, but 4K will keep the processor fully busy.

| Graphics card | Docker | Linux service |
|---|---|---|
| **Intel** (built in, since 2014) | with the one command it works by itself; in Compose remove the `#` from the `devices` block | steps below |
| **AMD** | the image has no driver: install the server as a service or [build your own image](../../../packaging/server/README.md#docker) | steps below |
| **NVIDIA** | not yet: FFmpeg in the image does not support it | steps below |
| **Raspberry Pi and other ARM** | not yet | by itself, if the system's FFmpeg can do it |

At start the server tries every method and takes the first one that works. The log shows which:

```bash
docker logs kinolune-server 2>&1 | grep 'transcoding ready' | tail -n 1       # Docker
journalctl -u kinolune-server | grep 'transcoding ready' | tail -n 1          # service
```

`encoder="h264_vaapi"`, `h264_qsv` or `h264_nvenc` means the graphics card; `libopenh264` or `libx264` means the processor. We have tested this little on real cards. If it is the processor, films still play, only the load is higher.

**Intel and AMD, service.** Install the drivers and your system's FFmpeg: only that one can use them.

```bash
curl -fsSL https://kinolune.com/install.sh | sh -s -- --service --with-vaapi
sudo apt install ffmpeg        # Fedora: sudo dnf install ffmpeg-free, Arch: sudo pacman -S ffmpeg
sudo systemctl restart kinolune-server
```

In Fedora `ffmpeg-free` and the stock AMD drivers do not encode H.264: you need the packages from RPM Fusion.

**NVIDIA, service.** Install NVIDIA's driver (`nvidia-smi` must show the card) and `ffmpeg` from your system, then restart the server.

To choose the method yourself or turn the card off, use the [settings file](#settings-file):

```toml
[transcode]
hwaccel = "vaapi"        # auto, none, nvenc, qsv, vaapi, amf, rkmpp, v4l2m2m
max_transcodes = 2       # how many films to convert at once
```

## A disc in the server's drive

Put an unprotected Blu-ray or DVD into the drive of the server, built in or USB, and your devices offer to watch it ([A disc in the drive](06-playback.md#a-disc-in-the-drive)). There is nothing to mount: the server reads the disc itself, and never writes to it. It only has to be allowed to read the drive:

- **Installed with one command, as a service, or Kinolune OS:** already allowed.
- **Installed with one command, in Docker:** allowed for the drives that were connected then. Connected a USB drive later? Run the same command again.
- **Your own Docker Compose:** uncomment the lines about `/dev/sr0` in `compose.yaml`. The drive has to be connected when the container starts.

## Free access away from home

With Kinolune+ there is nothing to set up ([how it works](#when-you-are-away-from-home)). Without it there are three ways. The fields named here are in the app: "Settings → Server → your server → More options", section "Access away from home". Open it once at home, near the server: the app remembers how to find the server.

**1. Tailscale: the easiest.** [Tailscale](https://tailscale.com/) joins your devices into a private network. It needs an account with them.

1. Install Tailscale on the server's computer and on the phone, and sign in to the same account.
2. Run one command on the server's computer, once. The server itself does not let Tailscale addresses (100.x.y.z) in; the command hands it connections from your private network only.

   ```bash
   sudo tailscale serve --bg --tcp 8487 tcp://localhost:8487
   ```

3. In the app fill in "Server address outside home": `https://<Tailscale name or address>:8487`. You can ignore the line saying that the server answers the home network only.

**2. Your own relay.** It passes on data that is already encrypted and cannot read it. Where the network allows, the connection becomes direct by itself; through the relay the quality is up to 4 Mbit/s.

- **Built into the server**, if your home has an internet address of its own. Add this to the [settings file](#settings-file) and forward TCP port 3340 on the router to the server's computer:

  ```toml
  [remote.relay_server]
  listen = "0.0.0.0:3340"
  url = "http://my-home.example.net:3340"     # how it looks from the internet
  ```

  Then in the app "How to connect outside home" → "The server's relay (built-in)".
- **On a rented server**, if the provider gives your home no address of its own (CGNAT). Any [iroh-relay](https://github.com/n0-computer/iroh) will do. In the app choose "Your own relay" and enter its address.

**3. Port forwarding or DDNS.** The whole internet can see the server then, so take this way only if the first two do not suit you, and set a long password.

1. Add `clients = "any"` at the very top of the [settings file](#settings-file).
2. Forward TCP port 8487 on the router to the server's computer. The server never opens router ports itself.
3. In the app fill in "Server address outside home": `https://my-home.example.net:8487`.

At the end press "Check": the app shows which way the connection goes.

## Backup

Two things need copying, and they should be **kept apart from each other**: the data (library, what you watched, people, settings) and the key that encrypts the passwords. The films themselves are not included.

**Linux service.** The server stops for a minute so that the database in the copy is whole:

```bash
sudo systemctl stop kinolune-server
sudo tar -czf kinolune-data-$(date +%F).tar.gz --exclude=./cache -C /var/lib/kinolune-server .
sudo cp /etc/kinolune-server/secrets.key kinolune-secrets.key
sudo cp /etc/kinolune-server/env kinolune-env
sudo systemctl start kinolune-server
```

If you made a `server.toml`, copy it too. Take the copies to another disk and the key to another place.

**Restoring**, on this computer or a new one. First install the server with the usual command, the same version as before or a newer one. Then:

```bash
sudo systemctl stop kinolune-server
sudo find /var/lib/kinolune-server -mindepth 1 -delete
sudo tar -xzf kinolune-data-<date>.tar.gz -C /var/lib/kinolune-server
sudo cp kinolune-env /etc/kinolune-server/env
sudo install -o root -g kinolune-server -m 0640 kinolune-secrets.key /etc/kinolune-server/secrets.key
sudo chown -R kinolune-server:kinolune-server /var/lib/kinolune-server
sudo systemctl start kinolune-server
```

The devices connect by themselves: to them it is the same server.

**Docker**, both the one command and Compose. If Docker asks for rights, run `sudo -i` first.

```bash
IMAGE=$(docker inspect -f '{{.Config.Image}}' kinolune-server)
docker stop kinolune-server
docker run --rm --user 0 --volumes-from kinolune-server --entrypoint tar "$IMAGE" \
  -cz --exclude=./cache -C /var/lib/kinolune-server . > kinolune-data.tar.gz
docker cp kinolune-server:/var/lib/kinolune-keys/secrets.key ./kinolune-secrets.key
docker start kinolune-server
```

Take both files to another disk, and the key to another place.

**Restoring in Docker.** First install the server the usual way, the same version as before or a newer one. Then, in the folder with the copy:

```bash
IMAGE=$(docker inspect -f '{{.Config.Image}}' kinolune-server)
docker stop kinolune-server
docker run --rm -i --user 0 --volumes-from kinolune-server --entrypoint sh "$IMAGE" \
  -c 'find /var/lib/kinolune-server -mindepth 1 -delete; tar -xz -C /var/lib/kinolune-server' < kinolune-data.tar.gz
docker run --rm -i --user 0 --volumes-from kinolune-server --entrypoint sh "$IMAGE" \
  -c 'cat > /var/lib/kinolune-keys/secrets.key' < kinolune-secrets.key
docker start kinolune-server
```

Every few months check that a copy can be restored, for example on another computer.

## If the keys may have leaked

If a copy of the server's data got into someone else's hands, give the server a new sign-in signing key. Every device is signed out and has to sign in again.

- Linux:

  ```bash
  sudo systemctl stop kinolune-server
  sudo -u kinolune-server env ALPHA_MEDIA_DATA_DIR=/var/lib/kinolune-server \
    ALPHA_MEDIA_SECRETS_KEY_FILE=/etc/kinolune-server/secrets.key alpha-media rotate-token-key
  sudo systemctl start kinolune-server
  ```

- Docker: `docker compose stop && docker compose run --rm kinolune-server rotate-token-key && docker compose start`.

## Windows and macOS

On a Mac use the command above with Docker Desktop. The apps do not find such a server by themselves: scan the QR code or enter the address from the server's page. Do not forward the server's port on your router: in Docker Desktop the server cannot tell your home network from the internet.

On Windows you install the server by hand, as a service: see the [guide](../../../packaging/server/README.md).
