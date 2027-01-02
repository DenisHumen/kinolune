# syntax=docker/dockerfile:1.7
# SPDX-License-Identifier: MPL-2.0
#
# Kinolune media server image (SRV-018, ADR-0184): a musl build of
# `alpha-media` on Alpine, with our LGPL FFmpeg for transcoding (SRV-008). Build from the repository root:
#
#   docker build -f packaging/server/Dockerfile -t kinolune-server .
#
# Multi-arch (linux/amd64, linux/arm64): CI builds each architecture natively
# on its own runner (.github/workflows/server.yml) and merges the manifests,
# so no stage needs QEMU.
#
# Runtime layout (same as the systemd unit, packaging/server/README.md):
#   /var/lib/kinolune-server  data (library, settings, TLS, secrets) — volume
#   /run/secrets/…            key of the secrets file, outside the volume
#                             (ALPHA_MEDIA_SECRETS_KEY_FILE, a Docker secret;
#                             BUG-044, docker/compose.yaml)
#   /media                    your media, mount read-only
#   8487/tcp                  HTTPS API (self-signed, pinned by clients)
#   5353/udp                  mDNS announce — needs `network_mode: host`

ARG RUST_IMAGE=rust:1.99.0-alpine3.22
ARG RUNTIME_IMAGE=alpine:3.22

FROM ${RUST_IMAGE} AS build
# musl-dev: crt for the static link; the C parts are ring and the bundled
# SQLite (libsqlite3-sys), both built with the system cc.
RUN apk add --no-cache musl-dev
WORKDIR /src
COPY . .
# Not a static program: a static one cannot load shared libraries, and the
# scanner reads durations and tracks with our LGPL FFmpeg, loaded at run time
# (pa-probe, ADR-0034). It brings its own C library and looks for everything
# in one directory, so the same files run in this image and, from the release
# archive, on any Linux (install-server.sh puts them there).
ENV KINOLUNE_HOME=/usr/local/lib/kinolune-server
# --features twitch: Twitch recordings on the server (SRV-016; the image is
# a full-flavour channel, ADR-0007).
ENV CARGO_PROFILE_RELEASE_STRIP=symbols \
    CARGO_TERM_COLOR=never
# SUB-030: our backend's address; empty: the server has no count of installs.
ARG KINOLUNE_ACCOUNT_URL=
# BUG-413: the project's TMDB key (DEC-008), baked in as in the apps: without
# it the server finds no posters and no descriptions. A build secret, so that
# it is in no layer and no history; a build without it asks for an own key.
RUN --mount=type=secret,id=tmdb \
    --mount=type=cache,id=kinolune-cargo-registry,target=/usr/local/cargo/registry \
    --mount=type=cache,id=kinolune-server-target,target=/src/target \
    CARGO_PA_TMDB_API_KEY="$(cat /run/secrets/tmdb 2>/dev/null || true)" \
    KINOLUNE_ACCOUNT_URL="$KINOLUNE_ACCOUNT_URL" RUSTFLAGS="-C target-feature=-crt-static" \
    cargo rustc --locked --release -p pa-server --features twitch --bin alpha-media -- \
      -C "link-arg=-Wl,-rpath,$KINOLUNE_HOME/lib" \
      -C "link-arg=-Wl,--dynamic-linker,$KINOLUNE_HOME/lib/ld-musl.so.1" \
 && install -D -m 0755 target/release/alpha-media /out/usr/local/bin/alpha-media \
 && mkdir -p /out/usr/local/lib && ln -s /usr/lib/kinolune-server "/out$KINOLUNE_HOME" \
 && mkdir -p /out/var/lib/kinolune-server /out/var/lib/kinolune-keys /out/media \
 && chmod 0700 /out/var/lib/kinolune-keys \
 && printf '%s\n' \
      'root:x:0:0:root:/root:/sbin/nologin' \
      'kinolune:x:10001:10001:Kinolune server:/var/lib/kinolune-server:/sbin/nologin' \
      > /out/passwd \
 && printf '%s\n' 'root:x:0:root' 'kinolune:x:10001:' > /out/group

# FFmpeg for transcoding (SRV-008, ADR-0191): our LGPL-2.1+ `ffmpeg` and
# `ffprobe` (tools/ffmpeg/server.sh), built on the runtime's Alpine against
# its dav1d, openh264 (BSD), zimg (WTFPL, `zscale` for HDR tone mapping,
# SRV-009), libva/libdrm (MIT) and zlib. Never Alpine's own
# ffmpeg package: it is GPL (x264, x265). Everything lands in
# /usr/lib/kinolune-server (programs, lib/ with the FFmpeg and system
# libraries, licences); the server runs it with LD_LIBRARY_PATH=lib.
FROM ${RUNTIME_IMAGE} AS ffmpeg
ARG FFMPEG_JOBS=4
RUN apk upgrade --no-cache && apk add --no-cache bash build-base curl xz nasm pkgconf patch \
      zlib-dev dav1d-dev openh264-dev zimg-dev libva-dev libdrm-dev patchelf
WORKDIR /src
COPY tools/ffmpeg tools/ffmpeg
RUN --mount=type=cache,id=kinolune-ffmpeg-src,target=/src/tools/ffmpeg/.cache \
    PA_FF_JOBS=${FFMPEG_JOBS} tools/ffmpeg/server.sh /out/usr/lib/kinolune-server \
 && cp /lib/ld-musl-*.so.1 /out/usr/lib/kinolune-server/lib/ld-musl.so.1 \
 && mkdir -p /usr/local/lib && ln -s /out/usr/lib/kinolune-server /usr/local/lib/kinolune-server \
 && for p in ffmpeg ffprobe; do \
      patchelf --set-interpreter /usr/local/lib/kinolune-server/lib/ld-musl.so.1 \
        /out/usr/lib/kinolune-server/$p || exit 1; \
    done \
 && LD_LIBRARY_PATH=/out/usr/lib/kinolune-server/lib \
    /out/usr/lib/kinolune-server/ffmpeg -hide_banner -encoders > /tmp/encoders \
 && grep -q libopenh264 /tmp/encoders && grep -q webvtt /tmp/encoders

# The finished files alone: a pull request that does not touch FFmpeg takes
# them from the published image instead of building them again
# (--build-context ffmpeg-files=…, .github/workflows/server.yml).
FROM scratch AS ffmpeg-files
COPY --from=ffmpeg /out/usr/lib/kinolune-server /usr/lib/kinolune-server

# The release archive: `docker buildx build --target bundle --output <dir>`.
FROM scratch AS bundle
COPY --from=build /out/usr/local/bin/alpha-media /alpha-media
COPY --from=ffmpeg-files /usr/lib/kinolune-server /kinolune-server

FROM ${RUNTIME_IMAGE}
# The base image is rebuilt rarely: its known holes (busybox, OpenSSL; 43 of
# them on 2026-12-25) are closed in the packages, so take those (SRV-027).
RUN apk upgrade --no-cache
# Video drivers (SRV-009): our FFmpeg finds them in /usr/lib/dri. Intel (MIT
# and BSD) is in the image, +15 MB to download. AMD (Mesa, MIT) brings LLVM,
# +105 MB more, and is only in an image built with
# --build-arg VIDEO_DRIVERS="intel amd". There is no Intel driver for ARM.
ARG VIDEO_DRIVERS=intel
RUN set -e; set -- ; for d in $VIDEO_DRIVERS; do case "$d-$(apk --print-arch)" in \
      intel-x86_64) set -- "$@" intel-media-driver ;; \
      intel-*) ;; \
      amd-*) set -- "$@" mesa-va-gallium ;; \
      *) echo "VIDEO_DRIVERS: intel, amd; not $d" >&2; exit 1 ;; \
    esac; done; \
    [ $# = 0 ] || apk add --no-cache "$@"
COPY packaging/server/licenses/ /usr/share/licenses/kinolune-video-drivers/
ARG VERSION=dev
LABEL org.opencontainers.image.title="Kinolune server" \
      org.opencontainers.image.description="Kinolune media server: your library over the home network" \
      org.opencontainers.image.source="https://github.com/DenisHumen/kinolune" \
      org.opencontainers.image.licenses="MPL-2.0" \
      org.opencontainers.image.version="${VERSION}" \
      app.kinolune.web-setup="1" \
      io.artifacthub.package.logo-url="https://raw.githubusercontent.com/DenisHumen/kinolune/main/design/brand/export/container/avatar-512.png"
# Own passwd/group with the service user (uid/gid 10001). Hardware decoding
# through /dev/dri needs the host's `render`/`video` group: `group_add` in
# compose or `--group-add` in docker run (packaging/server/README.md).
COPY --from=build /out/passwd /etc/passwd
COPY --from=build /out/group /etc/group
COPY --from=build /out/usr/local/ /usr/local/
COPY --from=build --chown=10001:10001 /out/var/lib/kinolune-server /var/lib/kinolune-server
# Key of the secrets file (BUG-044): compose.yaml mounts a volume of its own
# here and the server makes the key on the first start. A new named volume
# takes this directory's owner and mode (uid 10001, 0700).
COPY --from=build --chown=10001:10001 /out/var/lib/kinolune-keys /var/lib/kinolune-keys
COPY --from=build /out/media /media
COPY --from=ffmpeg-files /usr/lib/kinolune-server /usr/lib/kinolune-server
# NO_COLOR: plain log lines in `docker logs` (tracing-subscriber honours it).
ENV ALPHA_MEDIA_DATA_DIR=/var/lib/kinolune-server \
    ALPHA_MEDIA_LISTEN=0.0.0.0:8487 \
    ALPHA_MEDIA_CONTAINER=on \
    ALPHA_MEDIA_FFMPEG=/usr/lib/kinolune-server/ffmpeg \
    NO_COLOR=1
# SRV-030: root for one moment. The program starts the keeper, which deletes
# films for the owner and writes those sent from the app, nothing else, and goes on as 10001 without any right
# (server/src/keeper.rs). `--user 10001` works too: then films are deleted
# where that account may do it by itself.
ENV ALPHA_MEDIA_RUN_AS=10001
USER 0:0
WORKDIR /var/lib/kinolune-server
VOLUME ["/var/lib/kinolune-server"]
EXPOSE 8487/tcp 5353/udp
STOPSIGNAL SIGTERM
# `docker ps` and NAS panels show whether the server answers. Plain HTTP from
# the machine itself is always let in, with TLS on or off.
HEALTHCHECK --interval=60s --timeout=5s --start-period=300s --start-interval=3s --retries=3 \
  CMD ["/bin/sh", "-c", "a=${ALPHA_MEDIA_LISTEN:-:8487}; h=${a%:*}; case $h in ''|0.0.0.0|'[::]') h=127.0.0.1 ;; esac; wget -q -T 4 -O - \"http://$h:${a##*:}/health\" | grep -q '\"status\":\"ok\"'"]
ENTRYPOINT ["/usr/local/bin/alpha-media"]
