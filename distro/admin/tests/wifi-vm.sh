#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-071: Wi-Fi of the web management against the real NetworkManager and
# virtual networks (mac80211_hwsim) in a throwaway VM: WPA2, WPA3, open,
# hidden, one without addresses and one of a company; wrong passwords; a trial
# nobody confirms; the death of alpha-admin in the middle. The program runs as
# the user alpha-admin with our polkit rule, so the rule is checked too.
#
#   distro/admin/tests/wifi-vm.sh
#
# Needs: go (or its program in TEST_BIN), docker or podman, /dev/kvm. The kernel of the host is not touched:
# its own kernel boots from a small disk made of Fedora packages.
# Env: ENGINE, WORK_DIR, CONTAINER_PREFIX (default kinolune), TEST_BIN.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

P="${CONTAINER_PREFIX:-kinolune}"
IMAGE="${P}-wifi-lab"
W="${WORK_DIR}/wifi-admin"
[[ -r /dev/kvm ]] || die "/dev/kvm is not available"
mkdir -p "${W}"
W="$(cd "${W}" && pwd)"
rm -rf "${W:?}/ctx" "${W:?}/out"
mkdir -p "${W}/ctx" "${W}/out"

cleanup() { "${ENGINE}" rm -f "${P}-wifi-vm" "${P}-wifi-root" >/dev/null 2>&1 || true; }
trap cleanup EXIT
cleanup

log "Test program"
[[ -n "${TEST_BIN:-}" ]] && cp "${TEST_BIN}" "${W}/ctx/system.test" ||
    (cd "${DISTRO_DIR}/admin" && CGO_ENABLED=0 go test -c -o "${W}/ctx/system.test" ./internal/system)
cp "${DISTRO_DIR}/admin/tests/wifi-vm-inside.sh" "${DISTRO_DIR}/rootfs/usr/share/polkit-1/rules.d/50-alpha-admin.rules" "${W}/ctx/"
cat > "${W}/ctx/Dockerfile" <<'EOF'
FROM docker.io/library/fedora:45
RUN dnf -y -q install --setopt=install_weak_deps=False systemd systemd-udev dbus-broker polkit \
        kernel-core kernel-modules-core kernel-modules kernel-modules-internal dracut e2fsprogs \
        NetworkManager NetworkManager-wifi wpa_supplicant wireless-regdb hostapd dnsmasq iw iproute procps-ng \
    && dnf clean all \
    && v="$(ls /usr/lib/modules)" && cp "/usr/lib/modules/$v/vmlinuz" /vmlinuz \
    && dracut -q --no-hostonly --add-drivers "virtio_blk virtio_pci" -f /initrd "$v" \
    && useradd -r alpha-admin && systemctl enable NetworkManager \
    && printf '[Unit]\nAfter=NetworkManager.service\nWants=NetworkManager.service\n[Service]\nType=oneshot\nStandardOutput=tty\nStandardError=tty\nTTYPath=/dev/ttyS0\nExecStart=/lab/wifi-vm-inside.sh\nExecStopPost=/usr/bin/systemctl --no-block poweroff\n[Install]\nWantedBy=multi-user.target\n' > /etc/systemd/system/lab.service \
    && systemctl enable lab.service && systemctl mask serial-getty@ttyS0.service
COPY system.test wifi-vm-inside.sh /lab/
COPY 50-alpha-admin.rules /etc/polkit-1/rules.d/
RUN chmod 755 /lab /lab/* && chmod 644 /etc/polkit-1/rules.d/50-alpha-admin.rules
EOF
log "A small system with its own kernel"
"${ENGINE}" build -q -t "${IMAGE}" "${W}/ctx" >/dev/null
"${ENGINE}" create --name "${P}-wifi-root" "${IMAGE}" >/dev/null
"${ENGINE}" export "${P}-wifi-root" | "${ENGINE}" run --rm -i -v "${W}/out:/out" "${IMAGE}" bash -c "
    mkdir /r && tar -x -C /r && rm -f /r/.dockerenv && cp /vmlinuz /initrd /out/ &&
    truncate -s 4G /out/disk.raw && mke2fs -q -t ext4 -d /r /out/disk.raw && chown -R $(id -u):$(id -g) /out && chmod 644 /out/*"

log "Booting it"
"${ENGINE}" run --rm --name "${P}-wifi-vm" --init --device /dev/kvm --user "$(id -u):$(stat -c %g /dev/kvm)" -v "${W}/out:/out" \
    "${QEMU_IMAGE:-kinolune-qemu:f45}" timeout 900 qemu-system-x86_64 -enable-kvm -machine q35 -cpu host -smp 2 -m 2048 \
    -kernel /out/vmlinuz -initrd /out/initrd -append "root=/dev/vda rw console=ttyS0 quiet selinux=0 systemd.show_status=0" \
    -drive file=/out/disk.raw,if=virtio,format=raw,cache=unsafe -netdev user,id=n0 -device virtio-net-pci,netdev=n0 \
    -display none -monitor none -serial stdio -no-reboot < /dev/null | tee "${W}/wifi.log"
rm -f "${W:?}/out/disk.raw"
grep -q "WIFI LAB PASSED" "${W}/wifi.log" || die "Wi-Fi checks failed (see ${W}/wifi.log)"
log "ALL CHECKS PASSED"
