#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Licence texts of everything that is linked into the two programs here, for the image. As
# distro/welcome/licenses.sh: when both are on main, one script is enough.
#   licenses.sh FOLDER
set -euo pipefail
out="${1:?folder required}"
cd "$(dirname "$0")"
cargo tree --locked --package kinolune-server-setup --package kinolune-server-switch --edges normal --prefix none --format '{p}|{l}' | sort -u |
    while IFS='|' read -r package licence; do
        read -r name version _ <<< "${package}"
        [[ -n "${name}" && "${name}" != kinolune-server* ]] || continue
        version="${version#v}"
        folder="$(find "${CARGO_HOME:-${HOME}/.cargo}"/registry/src -maxdepth 2 -type d -name "${name}-${version}" -print -quit)"
        [ -n "${folder}" ] || { echo "no source of ${name} ${version}" >&2; exit 1; }
        mkdir -p "${out}/${name}-${version}"
        echo "${licence% (\*)}" > "${out}/${name}-${version}/SPDX"
        find "${folder}" -maxdepth 1 -type f \( -iname 'LICEN[SC]E*' -o -iname 'COPYING*' -o -iname 'NOTICE*' \) \
            -exec install -m 0644 -t "${out}/${name}-${version}" {} +
        # Packed without a text: the common one of the licence we may choose.
        [ -z "$(find "${out}/${name}-${version}" -type f ! -name SPDX)" ] || continue
        serde="$(find "${CARGO_HOME:-${HOME}/.cargo}"/registry/src -maxdepth 2 -type d -name 'serde-1*' -print -quit)"
        case "${licence}" in
            *Apache-2.0*) install -m 0644 "${serde}/LICENSE-APACHE" "${out}/${name}-${version}/LICENSE-APACHE" ;;
            MIT*)
                {
                    echo "Copyright (c) the authors of ${name}:"
                    sed -n '/^authors = \[/,/^\]/s/^ *"\(.*\)",$/\1/p' "${folder}/Cargo.toml"
                    echo
                    sed -n '/^Permission is hereby granted/,$p' "${serde}/LICENSE-MIT"
                } > "${out}/${name}-${version}/LICENSE-MIT" ;;
            *) echo "no licence text in ${name} ${version}: ${licence}" >&2; exit 1 ;;
        esac
    done
