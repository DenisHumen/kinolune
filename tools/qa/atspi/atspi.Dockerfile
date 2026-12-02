# SPDX-License-Identifier: MPL-2.0
#
# UI-059: the live e2e desktop (tools/qa/e2e/runner.Dockerfile, QA-016)
# plus a headless Wayland compositor (sway, grim for screenshots) and the
# AT-SPI bus with its Python bindings: the interface Orca reads.
ARG BASE=pa-test-e2e-runner:2
FROM ${BASE}
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      at-spi2-core dbus dbus-x11 gir1.2-atspi-2.0 grim python3-gi sway \
    && rm -rf /var/lib/apt/lists/*
