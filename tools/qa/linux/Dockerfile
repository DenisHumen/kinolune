# SPDX-License-Identifier: MPL-2.0
#
# The live Linux desktop of lq.sh: the e2e runner (tools/qa/e2e) plus
# headless sway, grim, wtype and wlrctl (virtual keyboard and pointer:
# the headless seat has no input devices), the AT-SPI bus and the runtime the app loads
# on demand: WebKitGTK 4.1 for the Twitch embed (dlopen, no -dev package)
# and the base GStreamer plugins it plays with. No restricted codecs, like
# a clean Ubuntu.
FROM pa-test-e2e-runner:2
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      at-spi2-core dbus dbus-x11 gir1.2-atspi-2.0 grim python3-gi sway wlrctl wtype \
      libwebkit2gtk-4.1-0 gstreamer1.0-plugins-base gstreamer1.0-plugins-good gstreamer1.0-gl \
      xdg-utils desktop-file-utils fonts-noto-core fonts-noto-color-emoji \
    && rm -rf /var/lib/apt/lists/*
