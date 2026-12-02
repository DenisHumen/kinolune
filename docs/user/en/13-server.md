<!-- SPDX-License-Identifier: MPL-2.0 -->

# Your own Kinolune server in one command

The Kinolune server is a program for an always-on computer, mini PC or NAS. It keeps your library and serves it to the Kinolune apps on your home network. It runs in your home, with no cloud and no sign-up. Your own server on your home network is free.

You do not need a server: Kinolune can read files straight from folders and NAS shares (see [Sources](02-sources.md)). A server gives all your devices one shared library, so each device does not scan it again.

## Linux: one command

For Debian, Ubuntu, Fedora, Arch and related systems with systemd, on x86_64 and ARM64 (Raspberry Pi 4/5).

```bash
curl -fsSL https://raw.githubusercontent.com/DenisHumen/kinolune/main/packaging/server/install-server.sh | sudo sh
```

The script installs what it needs and creates the system user `kinolune-server`, the data folder `/var/lib/kinolune-server` and a service that starts when the computer boots. At the end it prints the server address, the setup code and "Open Kinolune on your phone or TV: the server will be found automatically."

- **Setup code.** While the server has no owner, the script prints a one-time code like `ABCD-EFGH-JKLM-NPQR`. The app asks for it when you add the server; the first account becomes the owner. To show it again: `sudo cat /var/lib/kinolune-server/setup-code.txt`.
- **Access to your films.** The server needs to read your media folders, for example: `sudo setfacl -R -m u:kinolune-server:rX /srv/media`.
- **Home network only.** The server accepts connections only from your home network (addresses like 192.168.x.x or 10.x.x.x). If firewalld or ufw is on, the script opens port 8487 and mDNS for the home network only. The server cannot be reached from the internet.
- **Update:** run the same command again. Your library and settings are kept.
- **Remove:** `curl -fsSL …/install-server.sh | sudo sh -s -- --uninstall`. Your library and settings stay in `/var/lib/kinolune-server` and `/etc/kinolune-server`. If you install the server again, they come back. To delete them as well, add `--purge --yes`.
- **Intel/AMD hardware video:** add `--with-vaapi` and the script installs the VA-API drivers.
- **Log:** `journalctl -u kinolune-server -f`. **Settings:** `/etc/kinolune-server/env`. After you edit it, run `sudo systemctl restart kinolune-server`.
- **Secrets key.** The server's keys (sign-in signing, device family keys) are encrypted with `/etc/kinolune-server/secrets.key`, which only root can read. It is kept apart from the data: a copy of `/var/lib/kinolune-server` without it opens nothing. Keep a copy of the key apart from your data backups: without it, devices have to be connected to the server again.

Authenticity: the script checks the download against the release's `SHA256SUMS`. If [cosign](https://docs.sigstore.dev/) is installed, it also checks the signature of `SHA256SUMS`.

## Docker: one command

For any Linux with Docker, NAS devices included (Synology, QNAP, Unraid, TrueNAS) with Container Manager or Portainer.

```bash
mkdir kinolune-server && cd kinolune-server
curl -fsSLO https://raw.githubusercontent.com/DenisHumen/kinolune/main/packaging/server/docker/compose.yaml
openssl rand -hex 32 > kinolune-secrets.key
KINOLUNE_MEDIA=/path/to/media docker compose up -d
```

`kinolune-secrets.key` is the key that encrypts the server's keys (sign-in signing, device family keys). Docker hands it to the server as a secret; it is not in the data volume, so a stolen or copied backup of the volume opens nothing. Create the key once and keep a copy of it apart from backups of the volume. If the key is lost, devices have to be connected to the server again.

- You can also set the media folder in a `.env` file next to `compose.yaml`: `KINOLUNE_MEDIA=/volume1/video`.
- The server uses the host network (`network_mode: host`) so that the apps can find it by themselves.
- **Update:** `docker compose pull && docker compose up -d`. **Log:** `docker compose logs -f`.
- **Setup code.** On the first start the server writes to the log (`docker compose logs kinolune-server`) that the code is in `/var/lib/kinolune-server/setup-code.txt`. To show it: `docker compose exec kinolune-server cat /var/lib/kinolune-server/setup-code.txt`. The app asks for it when you add the server.
- Hardware video (`/dev/dri`) is off by default. To turn it on, uncomment the `devices` block in `compose.yaml`.
- **Set up earlier, without a key?** Download the new `compose.yaml`, create the key (`openssl rand -hex 32 > kinolune-secrets.key`) and run `docker compose up -d`. The server re-encrypts its secrets with the new key and deletes the old key from the volume.

## If the keys may have leaked

If a copy of the server's data got into someone else's hands, give the server a new sign-in signing key. Every device is signed out and has to sign in again.

- Linux:

  ```bash
  sudo systemctl stop kinolune-server
  sudo systemd-run --wait --pipe -p User=kinolune-server \
    -p LoadCredential=secrets-key:/etc/kinolune-server/secrets.key \
    -E ALPHA_MEDIA_DATA_DIR=/var/lib/kinolune-server /usr/local/bin/alpha-media rotate-token-key
  sudo systemctl start kinolune-server
  ```

- Docker: `docker compose stop && docker compose run --rm kinolune-server rotate-token-key && docker compose start`.

## Connecting

Open Kinolune on a phone, computer or TV on the same network. The app finds the server by itself over mDNS. If it does not, enter the address the script printed (`https://192.168.1.10:8487`). The app offers to set up a new server: enter the setup code and create the owner account.

## Windows and macOS

For now you install the server on Windows and macOS by hand, as a service: see the [guide](../../packaging/server/README.md). An installer for these systems will come later.
