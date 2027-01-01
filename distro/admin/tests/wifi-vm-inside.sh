#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# The inner half of wifi-vm.sh: runs as root in its throwaway VM only.
set -uo pipefail
fail() {
    echo "FAIL $*"
    journalctl -b --no-pager -u NetworkManager -u wpa_supplicant | tail -60
    cat /run/ap/*.log 2>/dev/null | tail -30
    exit 1
}
[[ "$(systemd-detect-virt)" == kvm && -x /lab/system.test ]] || { echo "only in the VM" >&2; exit 2; }

pass=kinolune-test-123
mkdir -p /run/ap
modprobe mac80211_hwsim radios=7 || fail "no virtual radios"
udevadm settle
ip netns add ap
# The first radio is the server's; the others stand elsewhere in the house.
mapfile -t phys < <(for p in /sys/class/ieee80211/*; do echo "$(< "$p/index") ${p##*/}"; done | sort -n | cut -d' ' -f2)
((${#phys[@]} == 7)) || fail "radios: ${phys[*]}"
for i in 1 2 3 4 5 6; do iw phy "${phys[i]}" set netns name ap || fail "radio $i"; done
mapfile -t ifs < <(ip netns exec ap ls /sys/class/net | grep -v '^lo$')
((${#ifs[@]} == 6)) || fail "access points: ${ifs[*]}"
ip -n ap link set lo up

ap() { # NUMBER SSID DHCP(yes|no) LINES...
    local dev="${ifs[$1]}" net="192.168.$((77 + $1))" ssid="$2" dhcp="$3"
    shift 3
    ip -n ap addr add "${net}.1/24" dev "${dev}"
    printf '%s\n' "interface=${dev}" driver=nl80211 "ssid=${ssid}" hw_mode=g channel=6 "$@" > "/run/ap/${ssid}.conf"
    ip netns exec ap hostapd -B -f "/run/ap/${ssid}.log" "/run/ap/${ssid}.conf" >/dev/null || fail "access point ${ssid}"
    [[ "${dhcp}" == no ]] || ip netns exec ap dnsmasq --interface="${dev}" --bind-interfaces --except-interface=lo --port=0 \
        --dhcp-range="${net}.10,${net}.50,1h" --pid-file="/run/ap/${ssid}.pid" --dhcp-leasefile="/run/ap/${ssid}.leases" || fail "DHCP of ${ssid}"
}
wpa2=(wpa=2 wpa_key_mgmt=WPA-PSK rsn_pairwise=CCMP "wpa_passphrase=${pass}")
ap 0 kn-wpa2 yes "${wpa2[@]}"
ap 1 kn-open yes
ap 2 kn-sae yes wpa=2 wpa_key_mgmt=SAE rsn_pairwise=CCMP ieee80211w=2 "sae_password=${pass}"
ap 3 kn-hidden yes "${wpa2[@]}" ignore_broadcast_ssid=1
ap 4 kn-silent no
ap 5 kn-office no wpa=2 wpa_key_mgmt=WPA-EAP rsn_pairwise=CCMP ieee8021x=1 own_ip_addr=127.0.0.1 auth_server_addr=127.0.0.1 auth_server_shared_secret=none

cable="$(nmcli -g DEVICE,TYPE device | sed -n 's/:ethernet$//p')"
nm-online -q -t 30 || fail "no cable"
lab() { runuser -u alpha-admin -- env KINOLUNE_WIFI_LAB="$1" /lab/system.test -test.run '^TestWifiLab$' -test.v -test.timeout 10m; }

echo "== with a cable"
lab cable || fail "with a cable"
[[ "$(stat -c %a /etc/NetworkManager/system-connections/kn-wpa2.nmconnection)" == 600 ]] || fail "the password is open to others"
echo "== without a cable"
nmcli device disconnect "${cable}" >/dev/null || fail "the cable stays"
lab alone || fail "without a cable"
# The program is gone in the middle of a trial: NetworkManager goes back.
[[ "$(nmcli -g GENERAL.CONNECTION device show "$(iw dev | sed -n 's/.*Interface //p' | head -1)")" == kn-wpa2 ]] || fail "the trial is not running"
for _ in $(seq 40); do
    sleep 1
    now="$(nmcli -g NAME,TYPE connection show --active | sed -n 's/:802-11-wireless$//p')"
    [[ "${now}" == kn-open ]] && break
done
[[ "${now}" == kn-open ]] || fail "nobody went back: ${now}"
echo "WIFI LAB PASSED"
