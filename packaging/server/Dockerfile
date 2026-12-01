# syntax=docker/dockerfile:1.7
# SPDX-License-Identifier: MPL-2.0
#
# Kinolune media server image (SRV-018, ADR-NNNN): a static musl build of
# `alpha-media` on Alpine. Build from the repository root:
#
#   docker build -f packaging/server/Dockerfile -t kinolune-server .
#
# Multi-arch (linux/amd64, linux/arm64): CI builds each architecture natively
# on its own runner (.github/workflows/server.yml) and merges the manifests,
# so the build stage needs no QEMU. The runtime stage has no RUN steps: it
# only copies files, so a cross-platform buildx build works without QEMU too
# once the build stage runs natively.
#
# Runtime layout (same as the systemd unit, packaging/server/README.md):
#   /var/lib/kinolune-server  data (library, settings, TLS, secrets) — volume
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
ENV CARGO_PROFILE_RELEASE_STRIP=symbols \
    CARGO_TERM_COLOR=never
RUN --mount=type=cache,id=kinolune-cargo-registry,target=/usr/local/cargo/registry \
    --mount=type=cache,id=kinolune-server-target,target=/src/target \
    cargo build --locked --release -p pa-server --bin alpha-media \
 && install -D -m 0755 target/release/alpha-media /out/usr/local/bin/alpha-media \
 && mkdir -p /out/var/lib/kinolune-server /out/media \
 && printf '%s\n' \
      'root:x:0:0:root:/root:/sbin/nologin' \
      'kinolune:x:10001:10001:Kinolune server:/var/lib/kinolune-server:/sbin/nologin' \
      > /out/passwd \
 && printf '%s\n' 'root:x:0:root' 'kinolune:x:10001:' > /out/group

FROM ${RUNTIME_IMAGE}
ARG VERSION=dev
LABEL org.opencontainers.image.title="Kinolune server" \
      org.opencontainers.image.description="Kinolune media server: your library over the home network" \
      org.opencontainers.image.source="https://github.com/DenisHumen/kinolune" \
      org.opencontainers.image.licenses="MPL-2.0" \
      org.opencontainers.image.version="${VERSION}"
# Own passwd/group with the service user (uid/gid 10001). Hardware decoding
# through /dev/dri needs the host's `render`/`video` group: `group_add` in
# compose or `--group-add` in docker run (packaging/server/README.md).
COPY --from=build /out/passwd /etc/passwd
COPY --from=build /out/group /etc/group
COPY --from=build /out/usr/local/bin/alpha-media /usr/local/bin/alpha-media
COPY --from=build --chown=10001:10001 /out/var/lib/kinolune-server /var/lib/kinolune-server
COPY --from=build /out/media /media
# NO_COLOR: plain log lines in `docker logs` (tracing-subscriber honours it).
ENV ALPHA_MEDIA_DATA_DIR=/var/lib/kinolune-server \
    ALPHA_MEDIA_LISTEN=0.0.0.0:8487 \
    NO_COLOR=1
USER 10001:10001
WORKDIR /var/lib/kinolune-server
VOLUME ["/var/lib/kinolune-server"]
EXPOSE 8487/tcp 5353/udp
STOPSIGNAL SIGTERM
ENTRYPOINT ["/usr/local/bin/alpha-media"]
