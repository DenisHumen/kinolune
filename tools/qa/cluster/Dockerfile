# SPDX-License-Identifier: MPL-2.0
#
# One server of the cluster stand (run.py): two builds of `alpha-media` and
# libfaketime, which lets the stand move the clocks of all servers by days.
# The build context is a directory with the binaries `new` and `old`.
# iproute2, iptables, procps and sqlite3 are for the failures of chaos.py.
ARG BASE=ubuntu:26.04
FROM ${BASE}
RUN apt-get update \
 && apt-get install -y --no-install-recommends faketime ca-certificates \
    iproute2 iptables procps sqlite3 \
 && rm -rf /var/lib/apt/lists/* \
 && cp "$(find /usr/lib -name libfaketime.so.1 | head -n 1)" /usr/local/lib/libfaketime.so.1
COPY new /usr/local/bin/alpha-media-new
COPY old /usr/local/bin/alpha-media-old
