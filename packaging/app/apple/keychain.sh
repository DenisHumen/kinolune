#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# A keychain that lives for one signing step (PKG-008, PKG-012).
#
#   keychain.sh create <dir> <certificate kind>   e.g. "Developer ID Application"
#   keychain.sh delete <dir>
#
# create reads from the environment, never from arguments:
#   APPLE_P12           the certificate with its key, .p12 in base64
#   APPLE_P12_PASSWORD  its password
#   APPLE_API_KEY       optional: App Store Connect API key, text of the .p8
#   APPLE_API_KEY_ID    its id (names the file AuthKey_<id>.p8)
# and writes <dir>/signing.keychain-db, <dir>/identity.env (IDENTITY,
# IDENTITY_NAME, TEAM_ID) and <dir>/AuthKey_<id>.p8. The caller sets
# `trap 'keychain.sh delete <dir>' EXIT` before it calls create: delete also
# works after a create that failed half way, and twice in a row.
#
# For throw-away CI machines: it changes the keychain search list of the user
# until delete puts it back.
set -euo pipefail
umask 077

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
logic="$here/../../../tools/release/apple_signing.py"

die() { printf '::error::keychain.sh: %s\n' "$*" >&2; exit 1; }

[ $# -ge 2 ] || die "usage: keychain.sh create <dir> <certificate kind> | delete <dir>"
# LibreSSL of macOS, not an OpenSSL 3 of Homebrew: that one opens no .p12 of
# Keychain Access without -legacy, and writes one `security` may refuse.
openssl=/usr/bin/openssl
command="$1"
dir="$2"
keychain="$dir/signing.keychain-db"
# The paths go into the command language of `security -i`, and delete removes
# the folder: only an absolute path that names a signing folder.
[[ "$dir" =~ ^/[A-Za-z0-9._/@+-]+/apple-signing$ ]] || die "the folder must be an absolute path without spaces that ends in /apple-signing"

# Commands on stdin, so that no password is in a process list.
security_stdin() { security -i >/dev/null 2>"$dir/security.log"; }

search_list() { security list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//'; }

delete() {
    if [ -f "$dir/search-list" ]; then
        local old=() line
        while IFS= read -r line; do [ -z "$line" ] || old+=("$line"); done < "$dir/search-list"
        security list-keychains -d user -s ${old[@]+"${old[@]}"} || true
    fi
    if [ -e "$keychain" ]; then security delete-keychain "$keychain" || true; fi
    rm -rf "${dir:?}"
}

create() {
    local kind="$1" password transfer
    [ -n "${APPLE_P12:-}" ] && [ -n "${APPLE_P12_PASSWORD:-}" ] || die "APPLE_P12 or APPLE_P12_PASSWORD is empty"
    [ ! -e "$dir" ] || die "$dir exists"
    mkdir -p "$dir"
    # Letters and digits only: they need no quoting for `security -i`.
    password="$("$openssl" rand -hex 24)"
    transfer="$("$openssl" rand -hex 24)"

    printf '%s' "$APPLE_P12" | tr -d '\r\n' | "$openssl" base64 -d -A > "$dir/owner.p12" || true
    [ -s "$dir/owner.p12" ] || die "the .p12 secret is not base64 (make it with: base64 -i file.p12 | pbcopy)"
    # `security import` takes the password as text of a command. The owner's
    # password may hold any character, so the file is wrapped again under a
    # random one; the key goes through a pipe and is never on the disk open.
    # Key first, then the certificates: openssl reads them in that order.
    if ! {
        "$openssl" pkcs12 -in "$dir/owner.p12" -nocerts -nodes -passin env:APPLE_P12_PASSWORD &&
            "$openssl" pkcs12 -in "$dir/owner.p12" -nokeys -passin env:APPLE_P12_PASSWORD
    } 2>/dev/null | TRANSFER="$transfer" "$openssl" pkcs12 -export -passout env:TRANSFER -out "$dir/import.p12" 2>/dev/null; then
        die "the .p12 does not open: wrong password or not a certificate with its private key"
    fi
    rm -f "${dir:?}/owner.p12"

    # Under its final name only when complete: delete would put an empty list
    # back, and the user's keychains would be gone from it.
    search_list > "$dir/search-list.new" || die "the keychain search list cannot be read"
    mv "$dir/search-list.new" "$dir/search-list"
    # set-keychain-settings without -t and -l: no lock while Apple's notary
    # service works. -x: the key cannot be exported from the keychain.
    security_stdin <<COMMANDS || die "the keychain was not created: $(tail -n1 "$dir/security.log")"
create-keychain -p $password $keychain
set-keychain-settings $keychain
unlock-keychain -p $password $keychain
COMMANDS
    security_stdin <<COMMANDS || die "the certificate was not imported: $(tail -n1 "$dir/security.log")"
import $dir/import.p12 -k $keychain -f pkcs12 -P $transfer -x -T /usr/bin/codesign -T /usr/bin/security
COMMANDS
    # Without it codesign asks for the password in a window nobody sees.
    security_stdin <<COMMANDS || die "codesign got no access to the key: $(tail -n1 "$dir/security.log")"
set-key-partition-list -S apple-tool:,apple: -s -k $password $keychain
COMMANDS
    rm -f "${dir:?}/import.p12"

    # In front of the old list: codesign looks for the chain there too.
    local list=("$keychain") line
    while IFS= read -r line; do [ -z "$line" ] || list+=("$line"); done < "$dir/search-list"
    security list-keychains -d user -s "${list[@]}"

    security find-identity -v -p codesigning "$keychain" | python3 -B "$logic" identity "$kind" > "$dir/identity.env" \
        || die "no usable certificate"
    if [ "${GITHUB_ACTIONS:-}" = true ]; then
        # The name of the account holder is no secret, but it need not be in
        # a public log.
        sed -n 's/^IDENTITY_NAME=/::add-mask::/p' "$dir/identity.env"
    fi

    if [ -n "${APPLE_API_KEY:-}" ]; then
        [[ "${APPLE_API_KEY_ID:-}" =~ ^[A-Za-z0-9]+$ ]] || die "the id of the API key has characters other than letters and digits"
        case "$APPLE_API_KEY" in
            *"BEGIN PRIVATE KEY"*) ;;
            *) die "the API key is not the text of the .p8 file" ;;
        esac
        printf '%s\n' "$APPLE_API_KEY" > "$dir/AuthKey_$APPLE_API_KEY_ID.p8"
    fi
}

case "$command" in
    create) [ $# -eq 3 ] || die "create needs the certificate kind"; create "$3" ;;
    delete) delete ;;
    *) die "unknown command: $command" ;;
esac
