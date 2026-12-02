# SPDX-License-Identifier: MPL-2.0
#
# Egress proxy for the self-hosted runners (ADR-0196): the only way out of
# the internal runner network. Public internet on ports 80/443 only; private,
# loopback, link-local and CGNAT ranges are refused.
FROM ubuntu:24.04@sha256:261d8cb462e9e7dba34577fd5e443220b1d9cc650157958bbab4523a5c5124e2
RUN apt-get update -qq \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends squid-openssl ca-certificates \
 && rm -rf /var/lib/apt/lists/*
COPY squid.conf /etc/squid/squid.conf
USER proxy
EXPOSE 3128
CMD ["squid", "-N", "-f", "/etc/squid/squid.conf"]
