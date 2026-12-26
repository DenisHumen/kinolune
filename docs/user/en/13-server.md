<!-- SPDX-License-Identifier: MPL-2.0 -->

# Your own Kinolune server in one command

The Kinolune server is a program for an always-on computer, mini PC or NAS. It keeps your library and serves it to the Kinolune apps on your home network. It runs in your home, with no cloud and no sign-up. Your own server on your home network is free.

You do not need a server: Kinolune can read files straight from folders and NAS shares (see [Sources](02-sources.md)). A server gives all your devices one shared library, so each device does not scan it again.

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

The server only reads your films, and only your home network can connect to it (on a Mac with Docker Desktop see [below](#windows-and-macos)). On a computer with an address on the internet, such as a rented server, the script tells you how to open the page.

Run the command in a script, with nobody to answer? End it with ` --yes`, otherwise a first install stops at the question.

| I want to | Command or place |
|---|---|
| change folders, add a person | open the server's page again |
| let the server see only one folder | end the command with ` --media /path/to/films` |
| update | the same command again; if the new version does not start, the old one comes back with its data |
| remove, keep the library | the same command, ending with ` --uninstall` |
| remove everything | the same command, ending with ` --uninstall --purge` |

If something is wrong, the script says what: Docker is not running, the port is taken, a folder is missing. If a folder cannot be read, the page shows the command that allows it.

The rest of this page is for those who want the details.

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
- **Access to your films.** The server needs to read your media folders, for example: `sudo setfacl -R -m u:kinolune-server:rX /srv/media`.
- **Home network only.** The server accepts connections only from your home network (addresses like 192.168.x.x or 10.x.x.x). If firewalld or ufw is on, the script opens port 8487 and mDNS for the home network only. The server cannot be reached from the internet.
- **Update:** run the same command again. Your library and settings are kept. If the power went out during an update, run the command once more: it keeps what the server has saved since then.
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
KINOLUNE_MEDIA=/path/to/media docker compose up -d
```

The key that encrypts the server's keys (sign-in signing, device family keys) is made by the server on its first start in a volume of its own, `kinolune-keys`, not in the data volume: a stolen or copied backup of the data volume opens nothing. Keep a copy of the key apart from the backups of the data:

```bash
docker compose cp kinolune-server:/var/lib/kinolune-keys/secrets.key ./kinolune-secrets.key
```

If the key is lost, your devices have to be connected to the server again. If your backup takes all Docker volumes at once, keep the key as a file of your own (a Docker secret): see `packaging/server/README.md`.

- You can also set the media folder in a `.env` file next to `compose.yaml`: `KINOLUNE_MEDIA=/volume1/video`.
- The server uses the host network (`network_mode: host`) so that the apps can find it by themselves.
- **Update:** `docker compose pull && docker compose up -d`. **Log:** `docker compose logs -f`.
- **Setup code.** On the first start the server writes to the log (`docker compose logs kinolune-server`) that the code is in `/var/lib/kinolune-server/setup-code.txt`. To show it: `docker compose exec kinolune-server cat /var/lib/kinolune-server/setup-code.txt`. The app asks for it when you add the server.
- Docker does not use the graphics card yet: the image has no drivers. If you need it, install the server as a [service](#video-on-the-graphics-card).
- **Set up earlier, without a key?** Download the new `compose.yaml` and run `docker compose up -d`. The server makes the key, re-encrypts its secrets with it and deletes the old key from the data volume.

## Settings file

The server's page is enough for most people. The file is needed for the sections below.

- **Linux service:** create `/etc/kinolune-server/server.toml` and connect it once:

  ```bash
  echo 'ALPHA_MEDIA_CONFIG=/etc/kinolune-server/server.toml' | sudo tee -a /etc/kinolune-server/env
  sudo systemctl restart kinolune-server
  ```

- **Docker Compose:** put `server.toml` next to `compose.yaml`, add `ALPHA_MEDIA_CONFIG: /etc/kinolune/server.toml` to `environment` and `- ./server.toml:/etc/kinolune/server.toml:ro` to `volumes`, then run `docker compose up -d`.

Restart the server after every change: `sudo systemctl restart kinolune-server` or `docker compose restart`. If the file has a mistake, the server does not start and its log says what is wrong.

## Video on the graphics card

The server usually sends a film as it is and needs no graphics card. The card helps when a film has to be converted while you watch: the device cannot play it, you are away from home, or you are preparing a smaller copy to download. All of this works without a card too, but 4K will keep the processor fully busy.

At start the server tries every method and takes the first one that works. The log shows which:

```bash
journalctl -u kinolune-server | grep -E 'hardware test run|transcoding ready' | tail     # service
docker compose logs kinolune-server | grep -E 'hardware test run|transcoding ready'       # Docker
```

`encoder="h264_vaapi"`, `h264_qsv` or `h264_nvenc` means the graphics card; `libopenh264` or `libx264` means the processor.

| Graphics card | Linux service | Docker |
|---|---|---|
| **Intel** (built in, since 2014) and **AMD** | supported: steps below | not yet: the image has no drivers. The server converts on the processor |
| **NVIDIA** | supported with the system's FFmpeg and NVIDIA's own driver: steps below | not yet: FFmpeg in the image has no NVENC |
| **Raspberry Pi and other ARM** | found by itself if the system's FFmpeg can do it; little tested | not yet |

This has hardly been tested on real graphics cards yet. After restarting the server, check with the command above which `encoder` it chose. If it is the processor, films still play, only the load is higher.

**Intel and AMD.** Install the drivers and your system's FFmpeg: only that one can use them.

```bash
curl -fsSL https://kinolune.com/install.sh | sh -s -- --service --with-vaapi
sudo apt install ffmpeg        # Fedora: sudo dnf install ffmpeg-free, Arch: sudo pacman -S ffmpeg
sudo systemctl restart kinolune-server
```

In Fedora `ffmpeg-free` and the stock AMD drivers do not encode H.264: you need the packages from RPM Fusion.

**NVIDIA.** Install NVIDIA's driver (`nvidia-smi` must show the card) and `ffmpeg` from your system, then restart the server.

To choose the method yourself or turn the card off, use the [settings file](#settings-file):

```toml
[transcode]
hwaccel = "vaapi"        # auto, none, nvenc, qsv, vaapi, amf, rkmpp, v4l2m2m
max_transcodes = 2       # how many films to convert at once
```

## Watching away from home

By default the server is visible in the home network only. There are three ways to watch it from elsewhere, all free. **Do not open port 8487 to the internet.**

**1. Tailscale: the easiest.** [Tailscale](https://tailscale.com/) joins your devices into a private network. It needs an account with them.

1. Install Tailscale on the server's computer and on the phone, and sign in to the same account.
2. Run one command on the server's computer, once: the server itself does not let Tailscale addresses (100.x.y.z) in, and this hands it connections from your private network only.

   ```bash
   sudo tailscale serve --bg --tcp 8487 tcp://localhost:8487
   ```

3. In Kinolune add the address: "Settings → Server → your server → Remote access → Server address outside home": `https://<Tailscale name or address>:8487`.

**2. Kinolune's own connection.** The app and the server find each other directly, with nobody's servers in between.

1. Turn it on in the [settings file](#settings-file):

   ```toml
   [remote]
   enabled = true
   port = 41641             # any free UDP port
   ```

2. On the router forward this UDP port to the server's computer. The server never opens router ports itself.
3. **At home**, in the same network as the server, open "Settings → Server → your server → Remote access" in the app and turn it on: the app remembers how to find the server from outside. Enter your home's internet address or DDNS name there too.
4. "Check" shows which way the connection goes.

**3. Your own relay, when a direct connection is impossible.** This happens when the provider gives you no address of your own (CGNAT) or you are in a closed network. The relay passes on data that is already encrypted and cannot read it. Quality through it is up to 4 Mbit/s.

- **Built into the server.** One TCP port has to be forwarded:

  ```toml
  [remote]
  enabled = true
  relay = "builtin"

  [remote.relay_server]
  listen = "0.0.0.0:3340"
  url = "http://my-home.example.net:3340"     # how it looks from the internet
  ```

  In the app choose "The server's relay (built-in)".
- **On a rented server**, for CGNAT, when no port can be forwarded at home. Any [iroh-relay](https://github.com/n0-computer/iroh) will do: `relay = "https://relay.example.net"`, and in the app "Your own relay" with the same address.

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

**Docker Compose** (in the folder with `compose.yaml`):

```bash
docker compose stop
docker compose cp kinolune-server:/var/lib/kinolune-server ./kinolune-data
docker compose cp kinolune-server:/var/lib/kinolune-keys/secrets.key ./kinolune-secrets.key
docker compose start
```

Restoring:

```bash
docker compose down --volumes        # deletes the current data of the server
docker compose create
docker compose cp ./kinolune-data/. kinolune-server:/var/lib/kinolune-server
docker compose cp ./kinolune-secrets.key kinolune-server:/var/lib/kinolune-keys/secrets.key
docker compose run --rm --user 0 --cap-add CHOWN --cap-add DAC_OVERRIDE --entrypoint chown kinolune-server \
  -R 10001:10001 /var/lib/kinolune-server /var/lib/kinolune-keys
docker compose start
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

On Windows you install the server by hand, as a service: see the [guide](../../packaging/server/README.md).
