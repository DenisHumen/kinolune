# SPDX-License-Identifier: MPL-2.0
#
# The e2e runner (runner.Dockerfile, pa-test-e2e-runner:2) plus a headless
# Wayland desktop: sway with the wlroots headless backend and grim for the
# screenshots. `run.sh --wayland` builds it as pa-test-e2e-runner-wl:1 and
# runs the app under it with GDK_BACKEND=wayland (the owner's desktop is
# GNOME on Wayland; X11 is the legacy path).
FROM pa-test-e2e-runner:2
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      grim sway \
    && rm -rf /var/lib/apt/lists/*
