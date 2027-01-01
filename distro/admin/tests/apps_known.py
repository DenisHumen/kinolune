# SPDX-License-Identifier: MPL-2.0
"""KNOWN=1 apps-container.sh: Compose files the way well-known projects ask to write
them are started as they are (DIST-054). Only what the page asks a person for is
answered here: a folder in place of /path/to/…, a value without a default."""
import json
import os
import re
import subprocess
import sys

from apps_lib import POOLS, app, ask, get, ok, settled, sh

FILMS = f"{POOLS}/one/media/Films"

# name, file, port of its page, what the page has, problems a person has to answer
KNOWN = [
    ("vaultwarden", """services:
  vaultwarden:
    image: vaultwarden/server:latest
    container_name: vaultwarden
    restart: unless-stopped
    environment:
      DOMAIN: "https://vw.domain.tld"
    volumes:
      - ./vw-data/:/data/
    ports:
      - 8001:80
""", 8001, "vaultwarden", set()),
    ("gitea", """networks:
  gitea:
    external: false
services:
  server:
    image: docker.gitea.com/gitea:1.24
    container_name: gitea
    environment:
      - USER_UID=1000
      - USER_GID=1000
      - GITEA__database__DB_TYPE=postgres
      - GITEA__database__HOST=db:5432
      - GITEA__database__NAME=gitea
      - GITEA__database__USER=gitea
      - GITEA__database__PASSWD=gitea
    restart: always
    networks:
      - gitea
    volumes:
      - ./gitea:/data
      - /etc/timezone:/etc/timezone:ro
      - /etc/localtime:/etc/localtime:ro
    ports:
      - "3000:3000"
      - "222:22"
    depends_on:
      - db
  db:
    image: docker.io/library/postgres:14
    restart: always
    environment:
      - POSTGRES_USER=gitea
      - POSTGRES_PASSWORD=gitea
      - POSTGRES_DB=gitea
    networks:
      - gitea
    volumes:
      - ./postgres:/var/lib/postgresql/data
""", 3000, "gitea", set()),
    ("wordpress", """services:
  db:
    image: mysql:8.0
    command: '--default-authentication-plugin=mysql_native_password'
    volumes:
      - db_data:/var/lib/mysql
    restart: always
    environment:
      - MYSQL_ROOT_PASSWORD=somewordpress
      - MYSQL_DATABASE=wordpress
      - MYSQL_USER=wordpress
      - MYSQL_PASSWORD=wordpress
    expose:
      - 3306
      - 33060
  wordpress:
    image: wordpress:latest
    ports:
      - 8003:80
    restart: always
    volumes:
      - wp_data:/var/www/html
    environment:
      - WORDPRESS_DB_HOST=db
      - WORDPRESS_DB_USER=wordpress
      - WORDPRESS_DB_PASSWORD=wordpress
      - WORDPRESS_DB_NAME=wordpress
volumes:
  db_data:
  wp_data:
""", 8003, "wordpress", set()),
    ("jellyfin", """services:
  jellyfin:
    image: jellyfin/jellyfin
    container_name: jellyfin
    ports:
      - 8096:8096/tcp
      - 7359:7359/udp
    volumes:
      - /path/to/config:/config
      - /path/to/cache:/cache
      - type: bind
        source: /path/to/media
        target: /media
    restart: 'unless-stopped'
    extra_hosts:
      - 'host.docker.internal:host-gateway'
""", 8096, "jellyfin", {"folder_pick"}),
    ("uptime kuma", """services:
  uptime-kuma:
    image: louislam/uptime-kuma:2
    restart: unless-stopped
    volumes:
      - ./data:/app/data
    ports:
      - "3001:3001"
""", 3001, "uptime kuma", set()),
    ("freshrss", """services:
  freshrss:
    image: freshrss/freshrss
    container_name: freshrss
    hostname: freshrss
    restart: unless-stopped
    logging:
      options:
        max-size: 10m
    volumes:
      - data:/var/www/FreshRSS/data
      - extensions:/var/www/FreshRSS/extensions
    ports:
      - 8080:80
    environment:
      TZ: Europe/Paris
      CRON_MIN: '3,33'
volumes:
  data:
  extensions:
""", 8080, "freshrss", set()),
    ("paperless", """services:
  broker:
    image: docker.io/library/redis:8
    restart: unless-stopped
    volumes:
      - redisdata:/data
  webserver:
    image: ghcr.io/paperless-ngx/paperless-ngx:latest
    restart: unless-stopped
    depends_on:
      - broker
    ports:
      - "8000:8000"
    volumes:
      - data:/usr/src/paperless/data
      - media:/usr/src/paperless/media
      - ./export:/usr/src/paperless/export
      - ./consume:/usr/src/paperless/consume
    environment:
      PAPERLESS_REDIS: redis://broker:6379
      PAPERLESS_SECRET_KEY: only-for-this-test
volumes:
  data:
  media:
  redisdata:
""", 8000, "paperless", set()),
    ("nextcloud", """volumes:
  nextcloud:
  db:
services:
  db:
    image: mariadb:lts
    restart: always
    command: --transaction-isolation=READ-COMMITTED
    volumes:
      - db:/var/lib/mysql
    environment:
      - MYSQL_ROOT_PASSWORD=root-example
      - MYSQL_PASSWORD=example
      - MYSQL_DATABASE=nextcloud
      - MYSQL_USER=nextcloud
  redis:
    image: redis:alpine
    restart: always
  app:
    image: nextcloud
    restart: always
    ports:
      - 8082:80
    depends_on:
      - redis
      - db
    volumes:
      - nextcloud:/var/www/html
    environment:
      - MYSQL_PASSWORD=example
      - MYSQL_DATABASE=nextcloud
      - MYSQL_USER=nextcloud
      - MYSQL_HOST=db
""", 8082, "nextcloud", set()),
    ("navidrome", """services:
  navidrome:
    image: deluan/navidrome:latest
    user: 1000:1000
    ports:
      - "4533:4533"
    restart: unless-stopped
    environment:
      ND_LOGLEVEL: info
    volumes:
      - "/path/to/data:/data"
      - "/path/to/your/music/folder:/music:ro"
""", 4533, "navidrome", {"folder_pick"}),
    ("audiobookshelf", """services:
  audiobookshelf:
    image: ghcr.io/advplyr/audiobookshelf:latest
    ports:
      - 13378:80
    volumes:
      - ./audiobooks:/audiobooks
      - ./podcasts:/podcasts
      - ./metadata:/metadata
      - ./config:/config
    restart: unless-stopped
    environment:
      - TZ=America/Toronto
""", 13378, "audiobookshelf", set()),
]

os.makedirs(FILMS, exist_ok=True)
sh(f"chgrp alpha-users {FILMS}; chmod 2775 {FILMS}")
only, failed = os.environ.get("ONLY", "").split(), []
for name, text, port, page, answers in KNOWN:
    if only and name not in only:
        continue
    made = subprocess.run(["/var/lab/make-app", "-", "two"], input=text, capture_output=True, text=True)
    ok(f"{name}: the file is read", made.returncode == 0, made.stderr)
    got = json.loads(made.stdout)
    stops = {p["code"] for p in got["problems"] or [] if p.get("fatal")}
    ok(f"{name}: only folders are asked for", stops == answers, got["problems"])
    for s in got["app"]["services"]:
        for m in s.get("mounts") or []:
            if "data" not in m and not m.get("folder", "").startswith(POOLS):
                if re.search("media|music", m["target"]):
                    m["folder"] = FILMS
                else:  # the page offers a folder of the app's own
                    m.pop("folder", None)
                    m.pop("write", None)
                    m["data"] = m["target"].strip("/").replace("/", "-")
    got["app"]["title"] = name
    r = ask("app_install", app={"app": got["app"]})
    ok(f"{name}: taken", r["ok"] and r.get("app"), r)
    ident = r["app"]["id"]
    a = settled(ident, 1200)
    html = get(port, "/", 180) if a and not a.get("error") else ""
    good = a["status"]["state"] == "running" and page in html.lower()
    print(f"{'ok' if good else 'FAILED'}: {name} works", flush=True)
    if not good:
        failed.append(name)
        print(json.dumps(app(ident))[:1500], html[:500], sep="\n")
        for u in sh(f"systemctl list-units --all --plain --no-legend 'kinolune-app-{ident}*.service' | cut -d' ' -f1", check=False).split():
            print(f"-- {u}", sh(f"journalctl -u {u} -n 150 --no-pager -o cat | grep -v '^$' | tail -70", check=False), sep="\n", flush=True)
        print(sh(f"journalctl -p warning -n 200 --no-pager -o cat | grep -v 'BTRFS\\|pids.max' | tail -15", check=False), flush=True)
    ask("app_remove", app={"id": ident}, erase=True, actor_password="Anna-pass-1")
    settled(ident)
    sh("podman image prune -af", check=False)
if failed:
    sys.exit(f"do not work as written: {', '.join(failed)}")
