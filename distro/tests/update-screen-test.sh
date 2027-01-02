#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-043: what kinolune-update-screen tells the start screen, on a pretended update. Seconds,
# no VM, no root.   distro/tests/update-screen-test.sh
set -euo pipefail
source "$(dirname "$0")/../scripts/lib.sh"
RUN="${DISTRO_DIR}/rootfs/usr/libexec/alpha/kinolune-update-screen"
T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT

# Each look at the unit moves the clock on by TICK/100 s; it is stopped after LASTS/100 s.
cat > "${T}/systemctl" <<'EOF'
#!/usr/bin/env bash
n="$(($(cat "${T}/now") + TICK))"
echo "${n}" > "${T}/now"
echo "$((n / 100)).$(printf %02d $((n % 100))) 0" > "${T}/uptime"
((n < 10000 + LASTS)) && echo deactivating || echo inactive
EOF
cat > "${T}/plymouth" <<'EOF'
#!/usr/bin/env bash
case "$1" in
    system-update) echo "${2#--progress=}" >> "${T}/bar" ;;
    display-message) echo "${2#--text=}" >> "${T}/words" ;;
esac
EOF
# shellcheck disable=SC2016 # read when it runs
printf '#!/bin/sh\necho "${KN_LANG}"\n' > "${T}/language"
chmod +x "${T}/systemctl" "${T}/plymouth" "${T}/language"
export T KL_SYSTEMCTL="${T}/systemctl" KL_PLYMOUTH="${T}/plymouth" KL_LANGUAGE="${T}/language" KL_UPTIME="${T}/uptime" KL_PAST="${T}/var/past" KL_STEP=0

update() { # update LANG LASTS TICK
    rm -f "${T}/bar" "${T}/words"
    echo 10000 > "${T}/now"
    echo "100.00 0" > "${T}/uptime"
    KN_LANG="$1" LASTS="$2" TICK="$3" bash "${RUN}"
    # Neither the bar nor the time ever goes back.
    sort -c -n "${T}/bar" || die "the bar went back: $(tr '\n' ' ' < "${T}/bar")"
    grep -oE '[0-9]+' "${T}/words" | sort -c -n -r || die "the time grew: $(tr '\n' ' ' < "${T}/words")"
    [[ "$(tail -1 "${T}/bar")" == 100 ]] || die "the bar did not reach the end"
}
has() { grep -qxF "$1" "${T}/words" || die "no «$1» in: $(tr '\n' ' ' < "${T}/words")"; }
hasnt() { ! grep -qF "$1" "${T}/words" || die "«$1» in: $(tr '\n' ' ' < "${T}/words")"; }

update ru 1000 50 # the first one, as long as expected
has "Устанавливаем обновление"
has "осталось ~10 с"
has "осталось ~5 с"
[[ "$(cat "${T}/var/past")" == 10 ]] || die "remembered: $(cat "${T}/var/past")"

update uk 6000 50 # three times longer: waits at 95 %, does not promise anything
has "Встановлюємо оновлення"
has "майже готово"
[[ "$(sort -n "${T}/bar" | tail -2 | head -1)" == 95 ]] || die "the bar passed 95 % before the end"

update en 1000 50 # 60 s expected now (of 10 and 60 the longer), done in 10
has "about 60 s left"
hasnt "almost done"

update "" 2000 50
[[ "$(wc -l < "${T}/var/past")" == 3 ]] || die "keeps more than three: $(cat "${T}/var/past")"

printf 'x\n0\n-5\n99999999\n' > "${T}/var/past" # a damaged file
update ru 500 50
has "осталось ~10 с"

log "update screen: words, bar, remembered times OK"
