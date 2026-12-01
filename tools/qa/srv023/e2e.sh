#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
#
# Run inside a Debian container with sway, grim, python3-gi, dbus-x11 and
# libmpv2 (see tools/qa/srv023/README.md):
#   docker run --rm --name pa-test-srv-023-e2e \
#     -v <bundle>:/app:ro -v <out>:/out -v <this dir>/e2e.sh:/e2e.sh:ro \
#     -v <this dir>/fake_shell.py:/fake_shell.py:ro -v <alpha-media>:/alpha-media:ro \
#     <image> bash /e2e.sh
# SRV-023 end to end in a container under headless sway (Wayland): a fresh
# server announces itself on the (container) LAN, the app is closed, the
# agent notifies, the "click" starts the app with the link, the app finds
# the server over mDNS and opens the setup.
export XDG_RUNTIME_DIR=/tmp/xdg; mkdir -p -m 700 $XDG_RUNTIME_DIR; export HOME=/tmp/home; mkdir -p $HOME
export WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=pixman
eval $(dbus-launch --sh-syntax)
printf "output HEADLESS-1 resolution 1280x800\n" > /tmp/sway.cfg
sway -c /tmp/sway.cfg >/out/sway.log 2>&1 & sleep 3
export WAYLAND_DISPLAY=$(ls $XDG_RUNTIME_DIR | grep -m1 "^wayland-[0-9]$")
unset DISPLAY; export GDK_BACKEND=wayland
python3 /fake_shell.py & sleep 1
DATA=$HOME/.local/share/app.kinolune; mkdir -p $DATA
echo "{\"onboarding_done\":\"true\",\"ui_locale\":\"ru\"}" > $DATA/preferences.json
# The app is closed: only the agent runs (as after login).
/app/kinolune --notice-agent --data-dir $DATA >/out/agent.log 2>&1 &
sleep 2
# A fresh server appears on the LAN.
mkdir -p /tmp/srv; ALPHA_MEDIA_DATA_DIR=/tmp/srv /alpha-media >/out/server.log 2>&1 &
for i in $(seq 60); do grep -q "^Notify" /out/notify.log 2>/dev/null && break; sleep 1; done
echo "--- notifications"; cat /out/notify.log
sleep 20
grim /out/e2e-setup.png; echo shot=$?
echo "--- processes"; ps -eo pid,rss,args | grep -E "kinolune|alpha-media" | grep -v grep
echo "--- shown"; cat $DATA/server-notices.json; echo
grep -iE "error|exception" /out/app.log 2>/dev/null | head -5
