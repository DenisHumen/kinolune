// SPDX-License-Identifier: MPL-2.0

package apps

import (
	"slices"
	"strings"
	"testing"
)

// Compose files the way well-known projects ask to write them (DIST-054): each
// is taken as it is, or says what is missing at which field.
func TestComposeOfKnownProjects(t *testing.T) {
	for _, c := range []struct {
		name, text string
		says       string // the problems, "code!" for one that stops
		asks       string
	}{
		{"vaultwarden", `services:
  vaultwarden:
    image: vaultwarden/server:latest
    container_name: vaultwarden
    restart: unless-stopped
    environment:
      DOMAIN: "https://vw.domain.tld"
    volumes:
      - ./vw-data/:/data/
    ports:
      - 80:80
`, "", ""},
		{"home assistant", `version: '3'
services:
  homeassistant:
    container_name: homeassistant
    image: "ghcr.io/home-assistant/home-assistant:stable"
    volumes:
      - /PATH_TO_YOUR_CONFIG:/config
      - /etc/localtime:/etc/localtime:ro
      - /run/dbus:/run/dbus:ro
    restart: unless-stopped
    privileged: true
    network_mode: host
`, "services.homeassistant.network_mode=refused(network_mode host)! services.homeassistant.privileged=refused(privileged)! services.homeassistant.volumes.0=folder_pick(/PATH_TO_YOUR_CONFIG)! services.homeassistant.volumes=refused(/run/dbus)!", ""},
		{"jellyfin", `services:
  jellyfin:
    image: jellyfin/jellyfin
    container_name: jellyfin
    user: 1000:1000
    ports:
      - 8096:8096/tcp
      - 7359:7359/udp
    volumes:
      - /path/to/config:/config
      - /path/to/cache:/cache
      - type: bind
        source: /path/to/media
        target: /media
      - type: bind
        source: /path/to/media2
        target: /media2
        read_only: true
    restart: 'unless-stopped'
    environment:
      - JELLYFIN_PublishedServerUrl=http://example.com
    extra_hosts:
      - 'host.docker.internal:host-gateway'
`, "services.jellyfin.extra_hosts=left_out(extra_hosts) services.jellyfin.volumes.0=folder_pick(/path/to/config)! services.jellyfin.volumes.1=folder_pick(/path/to/cache)! services.jellyfin.volumes.2=folder_pick(/path/to/media)! services.jellyfin.volumes.3=folder_pick(/path/to/media2)!", ""},
		{"gitea", `networks:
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
`, "networks=one_network", ""},
		{"pi-hole", `services:
  pihole:
    container_name: pihole
    image: pihole/pihole:latest
    ports:
      - "53:53/tcp"
      - "53:53/udp"
      - "80:80/tcp"
    environment:
      TZ: 'Europe/London'
      FTLCONF_webserver_api_password: 'correct horse battery staple'
    volumes:
      - './etc-pihole:/etc/pihole'
    cap_add:
      - NET_ADMIN
      - SYS_TIME
      - SYS_NICE
    restart: unless-stopped
`, "services.pihole.cap_add=refused(cap_add NET_ADMIN, SYS_TIME, SYS_NICE)!", ""},
		{"wordpress", `services:
  db:
    image: mysql:8.0
    command: '--default-authentication-plugin=mysql_native_password'
    volumes:
      - db_data:/var/lib/mysql
    restart: always
    environment:
      - MYSQL_ROOT_PASSWORD=somewordpress
      - MYSQL_DATABASE=wordpress
    expose:
      - 3306
      - 33060
  wordpress:
    image: wordpress:latest
    volumes:
      - wp_data:/var/www/html
    ports:
      - 80:80
    restart: always
    environment:
      - WORDPRESS_DB_HOST=db
      - WORDPRESS_DB_PASSWORD=wordpress
volumes:
  db_data:
  wp_data:
`, "", ""},
		{"portainer", `services:
  portainer:
    container_name: portainer
    image: portainer/portainer-ce:lts
    restart: always
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock
      - portainer_data:/data
    ports:
      - 9443:9443
      - 8000:8000
volumes:
  portainer_data:
    name: portainer_data
networks:
  default:
    name: portainer_network
`, "networks=one_network services.portainer.volumes=refused(/var/run/docker.sock)!", ""},
		{"immich", `name: immich
services:
  immich-server:
    container_name: immich_server
    image: ghcr.io/immich-app/immich-server:${IMMICH_VERSION:-release}
    volumes:
      - ${UPLOAD_LOCATION}:/data
      - /etc/localtime:/etc/localtime:ro
    env_file:
      - .env
    ports:
      - '2283:2283'
    depends_on:
      - redis
      - database
    restart: always
    healthcheck:
      disable: false
  redis:
    container_name: immich_redis
    image: docker.io/valkey/valkey:9
    healthcheck:
      test: redis-cli ping || exit 1
    restart: always
  database:
    container_name: immich_postgres
    image: ghcr.io/immich-app/postgres:14-vectorchord0.4.3-pgvectors0.2.0
    environment:
      POSTGRES_PASSWORD: ${DB_PASSWORD}
      POSTGRES_USER: ${DB_USERNAME}
      POSTGRES_DB: ${DB_DATABASE_NAME}
      POSTGRES_INITDB_ARGS: '--data-checksums'
    volumes:
      - ${DB_DATA_LOCATION}:/var/lib/postgresql/data
    shm_size: 128mb
    restart: always
volumes:
  model-cache:
`, "services.database.environment.POSTGRES_DB=variable(DB_DATABASE_NAME)! services.database.environment.POSTGRES_PASSWORD=variable(DB_PASSWORD)! services.database.environment.POSTGRES_USER=variable(DB_USERNAME)! services.database.volumes=variable(DB_DATA_LOCATION)! services.immich-server.env_file=env_file(.env)! services.immich-server.volumes=variable(UPLOAD_LOCATION)!", "UPLOAD_LOCATION DB_PASSWORD DB_USERNAME DB_DATABASE_NAME DB_DATA_LOCATION"},
		{"paperless", `services:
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
    env_file: docker-compose.env
    environment:
      PAPERLESS_REDIS: redis://broker:6379
volumes:
  data:
  media:
  redisdata:
`, "services.webserver.env_file=env_file(docker-compose.env)!", ""},
		{"wireguard", `services:
  wireguard:
    image: lscr.io/linuxserver/wireguard:latest
    container_name: wireguard
    cap_add:
      - NET_ADMIN
      - SYS_MODULE #optional
    environment:
      - PUID=1000
      - PGID=1000
      - TZ=Etc/UTC
    volumes:
      - /path/to/wireguard/config:/config
      - /lib/modules:/lib/modules #optional
    ports:
      - 51820:51820/udp
    sysctls:
      - net.ipv4.conf.all.src_valid_mark=1
    restart: unless-stopped
`, "services.wireguard.cap_add=refused(cap_add NET_ADMIN, SYS_MODULE)! services.wireguard.sysctls=refused(sysctls net.ipv4.conf.all.src_valid_mark=1)! services.wireguard.volumes.0=folder_pick(/path/to/wireguard/config)! services.wireguard.volumes=refused(/lib/modules)!", ""},
		{"ollama with a GPU", `services:
  ollama:
    image: ollama/ollama
    volumes:
      - ollama:/root/.ollama
    ports:
      - 11434:11434
    deploy:
      resources:
        reservations:
          devices:
            - driver: nvidia
              count: all
              capabilities: [gpu]
volumes:
  ollama: {}
`, "services.ollama.deploy=left_out(devices)", ""},
	} {
		got, err := ParseCompose([]byte(c.text), nil)
		if err != nil {
			t.Errorf("%s: %v", c.name, err)
			continue
		}
		var says []string
		for _, p := range got.Problems {
			s := p.Where + "=" + p.Code
			if p.Value != "" {
				s += "(" + p.Value + ")"
			}
			if p.Fatal {
				s += "!"
			}
			says = append(says, s)
			if p.Where == "" {
				t.Errorf("%s: no field: %+v", c.name, p)
			}
		}
		slices.Sort(says)
		if s := strings.Join(says, " "); s != c.says || strings.Join(got.Asks, " ") != c.asks {
			t.Errorf("%s:\n  %s\n  asks %s", c.name, s, strings.Join(got.Asks, " "))
		}
		if len(got.App.Services) == 0 {
			t.Errorf("%s: nothing was read", c.name)
		}
	}
}
