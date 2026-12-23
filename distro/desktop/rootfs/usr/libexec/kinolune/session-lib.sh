#!/usr/bin/bash
# SPDX-License-Identifier: MPL-2.0
# Kinolune OS Desktop (DIST-042): state of the launcher session. Source it.
#
# ${KL_STATE}/boot   what opens after a restart: tv (default) or desktop
# ${KL_STATE}/now    "<boot id> tv|desktop": the choice for this boot only
# ${KL_STATE}/level  "<boot id> 0|1|2": TV mode on KWin, on cage, given up
# ${KL_STATE}/fails  "<boot id> <uptime>" per crash of the TV mode
# ${KL_RUN}/end      why the running session is about to end:
#                    switch (asked for), quit (the app was closed), crash

KL_STATE="${KL_STATE:-${XDG_STATE_HOME:-${HOME}/.local/state}/kinolune-session}"
KL_RUN="${KL_RUN:-${XDG_RUNTIME_DIR:-/run/user/${UID}}/kinolune-session}"
KL_BOOT_ID="$(cat "${KL_BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}")"
# This many crashes of the TV mode within the window move it one level on.
KL_FAIL_LIMIT=3
KL_FAIL_WINDOW=60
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
kl_level() {
    local l
    l="$(kl_boot_get level)"
    case "${l}" in 1 | 2) echo "${l}" ;; *) echo 0 ;; esac
}

kl_end() { cat "${KL_RUN}/end" 2>/dev/null || true; }
kl_set_end() { printf '%s\n' "$1" > "${KL_RUN}/end"; }

# kl_fail WHAT: one more crash. True when it was one too many: the level went up.
kl_fail() {
    local now id at recent=()
    now="$(kl_uptime)"
    if [[ -r "${KL_STATE}/fails" ]]; then
        while read -r id at; do
            [[ "${id}" == "${KL_BOOT_ID}" ]] && ((now - at < KL_FAIL_WINDOW)) && recent+=("${id} ${at}")
        done < "${KL_STATE}/fails"
    fi
    recent+=("${KL_BOOT_ID} ${now}")
    kl_log "$1 (${#recent[@]} in ${KL_FAIL_WINDOW} s, level $(kl_level))"
    if ((${#recent[@]} < KL_FAIL_LIMIT)); then
        printf '%s\n' "${recent[@]}" > "${KL_STATE}/fails"
        return 1
    fi
    rm -f "${KL_STATE}/fails"
    local level
    level="$(kl_level)"
    ((level < 2)) && level=$((level + 1))
    kl_boot_set level "${level}"
    ((level == 2)) && kl_boot_set now desktop
    kl_log "TV mode keeps failing: level ${level}"
    return 0
}
