#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# MUS-010, MUS-009: the music of the app to a USB DAC on Linux, in a virtual machine:
# the kernel of Ubuntu, snd-usb-audio, ALSA, PipeWire with WirePlumber, our libmpv
# and the engine of the app. The DAC is usb_dac.py.
#
#   LIBMPV_DIR=<folder with libmpv.so.2> tools/qa/linux/usb-dac-vm.sh    # ~10 min, 12 GB
#
# Needs docker, KVM, Flutter in PATH and `flutter pub get` in pa_player. QEMU_IMAGE is an
# image with qemu-system-x86_64 (distro/tests), NAME begins the names of the containers.
set -euo pipefail
cd "$(dirname "$0")/../../.."
: "${LIBMPV_DIR:?the folder of our libmpv, see tools/mpv}"
NAME="${NAME:-kinolune-usb-dac}"
WORK="${WORK:-$(mktemp -d)}"
QEMU_IMAGE="${QEMU_IMAGE:-kinolune-qemu:f45}"
command -v flutter >/dev/null || { echo "no flutter in PATH" >&2; exit 1; }
flutter="$(dirname "$(dirname "$(readlink -f "$(command -v flutter)")")")"
# This folder is copied whole: it must be the SDK and nothing else.
[[ -f "$flutter/bin/flutter" && -d "$flutter/packages/flutter_test" ]] || { echo "not a Flutter SDK: $flutter" >&2; exit 1; }
cache="${PUB_CACHE:-$HOME/.pub-cache}"
mkdir -p "$WORK"
trap 'docker rm -f "$NAME-root" "$NAME-vm" >/dev/null 2>&1 || true; rm -f "$WORK/root.ext4"' EXIT

docker build -q -t "$NAME" - >/dev/null <<'EOF'
FROM ubuntu:26.04
RUN apt-get update -q && DEBIAN_FRONTEND=noninteractive apt-get install -yq --no-install-recommends \
    linux-image-generic initramfs-tools zstd systemd systemd-sysv dbus dbus-user-session libpam-systemd udev kmod python3 \
    pipewire pipewire-pulse pipewire-alsa wireplumber pulseaudio-utils alsa-utils rtkit \
    libpulse0 libasound2t64 libva2 libva-drm2 libegl1 libgl1 libdrm2 libgbm1 libwayland-client0 libvulkan1 \
    git unzip curl ca-certificates libfontconfig1 libsqlite3-0 e2fsprogs libarchive13t64 \
 && apt-get clean && useradd -m -G audio tester \
 && mkdir -p /var/lib/systemd/linger && touch /var/lib/systemd/linger/tester \
 && printf 'vhci_hcd\nsnd_usb_audio\n' > /etc/modules-load.d/dac.conf \
 && systemctl mask apt-daily.timer apt-daily-upgrade.timer serial-getty@ttyS0.service console-getty.service \
 && mkdir -p /etc/systemd/system/multi-user.target.wants && ln -s ../check.service /etc/systemd/system/multi-user.target.wants/
EOF
docker rm -f "$NAME-root" >/dev/null 2>&1 || true
docker create --name "$NAME-root" "$NAME" >/dev/null

cat > "$WORK/check.sh" <<EOF
#!/bin/bash
# The console of the VM is the log.
exec > /dev/ttyS0 2>&1
say() { echo "== \$*"; }
mkdir -p /tmp/dac
python3 /opt/usb_dac.py /tmp/dac & dac=\$!
sleep 4
chown -R tester /tmp/dac; chmod 777 /tmp/dac
chown -R tester "$PWD" "$flutter" "$cache" 2>/dev/null
cat /proc/asound/cards /proc/asound/card*/stream0
as() { runuser -u tester -- env HOME=/home/tester XDG_RUNTIME_DIR=/run/user/\$(id -u tester) DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/\$(id -u tester)/bus PUB_CACHE="$cache" PATH="$flutter/bin:\$PATH" "\$@"; }
for _ in \$(seq 60); do [[ -S /run/user/\$(id -u tester)/bus ]] && break; sleep 1; done
as systemctl --user start pipewire pipewire-pulse wireplumber
sleep 3
as pactl load-module module-null-sink sink_name=other
for s in \$(as pactl list short sinks | awk '/usb/{print \$2}'); do as pactl set-default-sink "\$s"; done
as pactl list short sinks; as pactl get-default-sink
say "the test"
# The snapshot itself: the scripts of Flutter would look for updates, and there is no network.
cd "$PWD/clients/flutter/packages/pa_player"
as env PA_USB_DAC=/tmp/dac LD_LIBRARY_PATH=/opt/mpv LIBMPV_LIBRARY_PATH=/opt/mpv/libmpv.so.2 FLUTTER_ROOT="$flutter" \\
    "$flutter/bin/cache/dart-sdk/bin/dart" "$flutter/bin/cache/flutter_tools.snapshot" test --no-pub --no-test-assets test/usb_dac_test.dart
rc=\$?
ls -la /tmp/dac
[[ \$rc == 0 ]] || tail -n 120 /tmp/mpv.log
dmesg | grep -i "usb\\|vhci" | tail -15
say "DAC DONE rc=\$rc"
kill \$dac; sync; echo o > /proc/sysrq-trigger
EOF
cat > "$WORK/check.service" <<'EOF'
[Unit]
After=systemd-user-sessions.service systemd-modules-load.service
[Service]
ExecStart=/opt/check.sh
[Install]
WantedBy=multi-user.target
EOF
chmod +x "$WORK/check.sh"
docker cp "$WORK/check.sh" "$NAME-root:/opt/check.sh"
docker cp "$WORK/check.service" "$NAME-root:/etc/systemd/system/check.service"
docker cp tools/qa/linux/usb_dac.py "$NAME-root:/opt/usb_dac.py"
docker cp -L "$LIBMPV_DIR" "$NAME-root:/opt/mpv"
tar -C / -c "${flutter#/}" | docker cp - "$NAME-root:/"
# Only the packages that pa_player and the tools of Flutter are built from.
python3 - "$cache" "$PWD/clients/flutter/packages/pa_player/.dart_tool/package_config.json" "$flutter/packages/flutter_tools/.dart_tool/package_config.json" <<'EOF' > "$WORK/packages"
import json, sys, urllib.parse
found = set()
for config in sys.argv[2:]:
    for p in json.load(open(config))["packages"]:
        found.add(urllib.parse.unquote(p["rootUri"]).removeprefix("file://").rstrip("/"))
print("\n".join(sorted(at.lstrip("/") for at in found if at.startswith(sys.argv[1]))))
EOF
tar -C / -c -T "$WORK/packages" | docker cp - "$NAME-root:/"
tar -C / -c --exclude=build "${PWD#/}/clients/flutter/packages" "${PWD#/}/design/flutter" | docker cp - "$NAME-root:/"
rm -rf "${WORK:?}/boot"
docker cp -L "$NAME-root:/boot" "$WORK/boot"
rm -f "$WORK/root.ext4"
truncate -s 12G "$WORK/root.ext4"
# With .dockerenv systemd believes it is in a container and ignores the kernel command line.
docker export "$NAME-root" | tar --delete .dockerenv | docker run --rm -i -e LC_ALL=C.UTF-8 -v "$WORK:/w" "$NAME" sh -c "mke2fs -q -t ext4 -d - /w/root.ext4 && chown $(id -u):$(id -g) /w/root.ext4"
docker rm "$NAME-root" >/dev/null

kernel=("$WORK"/boot/vmlinuz-*) initrd=("$WORK"/boot/initrd.img-*)
timeout "${LIMIT:-900}" docker run --rm --name "$NAME-vm" --device /dev/kvm --cpus 4 --memory 6g --user "$(id -u):$(stat -c %g /dev/kvm)" \
    -v "$WORK:$WORK" "$QEMU_IMAGE" qemu-system-x86_64 -enable-kvm -machine q35 -cpu host -smp 4 -m 4096 -nographic -no-reboot \
    -kernel "${kernel[0]}" -initrd "${initrd[0]}" -append "root=/dev/vda rw console=ttyS0 quiet" \
    -drive "file=$WORK/root.ext4,format=raw,if=virtio,cache=unsafe" -nic none | tee "$WORK/serial.log"
grep -q "DAC DONE rc=0" "$WORK/serial.log"
