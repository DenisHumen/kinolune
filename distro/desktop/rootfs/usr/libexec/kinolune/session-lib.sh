#!/usr/bin/bash
# SPDX-License-Identifier: MPL-2.0
# Kinolune OS Desktop (DIST-042): state of the launcher session. Source it.
#
# ${KL_STATE}/boot   what opens after a restart: tv (default) or desktop
# ${KL_STATE}/now    "<boot id> tv|desktop": the choice for this boot only
# ${KL_STATE}/level  "<boot id> 0|1|2": TV mode on KWin, on cage, given up
# ${KL_STATE}/fails  "<boot id> <uptime>" per crash of the TV mode
# ${KL_STATE}/desktop-level, desktop-fails   the same for the desktop: as the
#                    user set it up, with a clean profile, given up
# ${KL_RUN}/end      why the running session is about to end:
#                    switch (asked for), quit (the app was closed), crash

KL_STATE="${KL_STATE:-${XDG_STATE_HOME:-${HOME}/.local/state}/kinolune-session}"
KL_RUN="${KL_RUN:-${XDG_RUNTIME_DIR:-/run/user/${UID}}/kinolune-session}"
KL_BOOT_ID="$(cat "${KL_BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}")"
# This many crashes within the window move TV mode or the desktop one level on.
KL_FAIL_LIMIT=3
KL_FAIL_WINDOW=60
KL_DESKTOP_WINDOW=120
mkdir -p "${KL_STATE}" "${KL_RUN}"

kl_log() { logger -t kinolune-session -- "$*" 2>/dev/null || true; }
kl_uptime() { local up; read -r up _ < "${KL_UPTIME_FILE:-/proc/uptime}"; echo "${up%%.*}"; }

# kl_write FILE TEXT: a whole file or none, a power cut leaves no empty one.
kl_write() { printf '%s\n' "$2" > "$1.new" && mv -f "$1.new" "$1"; }

# Values that hold only until the next restart.
kl_boot_get() {
    local id value
    read -r id value 2>/dev/null < "${KL_STATE}/$1" || true
    [[ "${id:-}" == "${KL_BOOT_ID}" ]] && echo "${value}"
    return 0
}
kl_boot_set() { kl_write "${KL_STATE}/$1" "${KL_BOOT_ID} $2"; }

kl_default() {
    local w=""
    read -r w 2>/dev/null < "${KL_STATE}/boot" || true
    [[ "${w}" == desktop ]] && echo desktop || echo tv
}
kl_wanted() {
    local w
    w="$(kl_boot_get now)"
    case "${w}" in tv | desktop) echo "${w}" ;; *) kl_default ;; esac
}
# kl_level [desktop-]: how far the fallbacks went in this boot.
kl_level() {
    local l
    l="$(kl_boot_get "${1:-}level")"
    case "${l}" in 1 | 2) echo "${l}" ;; *) echo 0 ;; esac
}

kl_end() { cat "${KL_RUN}/end" 2>/dev/null || true; }
kl_set_end() { printf '%s\n' "$1" > "${KL_RUN}/end"; }

# kl_fail WHAT [desktop-]: one more crash. True when it was one too many: the
# level went up, and at level 2 the other session takes over.
kl_fail() {
    local now id at recent=() kind="${2:-}" window="${KL_FAIL_WINDOW}" name="TV mode" other=desktop
    [[ "${kind}" == desktop- ]] && window="${KL_DESKTOP_WINDOW}" name="the desktop" other=tv
    now="$(kl_uptime)"
    if [[ -r "${KL_STATE}/${kind}fails" ]]; then
        while read -r id at; do
            [[ "${id}" == "${KL_BOOT_ID}" ]] && ((now - at < window)) && recent+=("${id} ${at}")
        done < "${KL_STATE}/${kind}fails"
    fi
    recent+=("${KL_BOOT_ID} ${now}")
    kl_log "$1 (${#recent[@]} in ${window} s, level $(kl_level "${kind}"))"
    if ((${#recent[@]} < KL_FAIL_LIMIT)); then
        printf '%s\n' "${recent[@]}" > "${KL_STATE}/${kind}fails"
        return 1
    fi
    rm -f "${KL_STATE}/${kind}fails"
    local level
    level="$(kl_level "${kind}")"
    ((level < 2)) && level=$((level + 1))
    kl_boot_set "${kind}level" "${level}"
    ((level == 2)) && kl_boot_set now "${other}"
    kl_log "${name} keeps failing: level ${level}"
    return 0
}

# Both get a new chance: asked for by hand, or nothing else is left.
kl_forgive() { rm -f "${KL_STATE}"/{,desktop-}{level,fails}; }
