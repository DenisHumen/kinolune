#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Developer ID signature and notarization of the macOS release (PKG-008).
#
#   sign-release.sh <signing dir> <version> <out-dir> <ad-hoc.dmg>...
#
# Takes the images that package.sh made (ad-hoc signed, one per architecture)
# and writes images with the same names to <out-dir>:
#   1. the app out of the image, the text about the missing notarization
#      replaced;
#   2. every library, framework and extension signed, nested ones first, the
#      app last (tools/release/apple_signing.py order): hardened runtime,
#      secure timestamp, entitlements only from entitlements/<bundle id>.plist;
#   3. the app notarized and stapled: it starts without a network even after
#      it was copied out of the image;
#   4. a new image without the notes for unsigned builds, signed, notarized
#      and stapled;
#   5. Gatekeeper asked about both (spctl).
# <signing dir> comes from packaging/app/apple/keychain.sh create; the key id
# and issuer of the API key are in APPLE_API_KEY_ID and APPLE_API_ISSUER_ID.
# Any failure stops: nothing half signed is left in <out-dir>.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
logic="$here/../../../tools/release/apple_signing.py"

die() { printf '::error::sign-release.sh: %s\n' "$*" >&2; exit 1; }
log() { printf 'sign-release.sh: %s\n' "$*" >&2; }

[ $# -ge 4 ] || die "usage: sign-release.sh <signing dir> <version> <out-dir> <ad-hoc.dmg>..."
signing="$1"
version="$2"
mkdir -p "$3"
out="$(cd "$3" && pwd)"
shift 3
keychain="$signing/signing.keychain-db"
api_key="$signing/AuthKey_${APPLE_API_KEY_ID:?}.p8"
: "${APPLE_API_ISSUER_ID:?}"
[ -f "$api_key" ] || die "no API key in $signing"
identity="$(sed -n 's/^IDENTITY=//p' "$signing/identity.env")"
team="$(sed -n 's/^TEAM_ID=//p' "$signing/identity.env")"
[ -n "$identity" ] && [ -n "$team" ] || die "no certificate in $signing"

work="$(mktemp -d)"
mounted=""
cleanup() {
    [ -z "$mounted" ] || hdiutil detach -quiet "$mounted" || true
    rm -rf "${work:?}"
}
trap cleanup EXIT

# The timestamp server of Apple is sometimes busy: three tries.
sign() {
    local try
    for try in 1 2 3; do
        if codesign --force --sign "$identity" --keychain "$keychain" --timestamp "$@"; then return 0; fi
        [ "$try" = 3 ] || sleep $((try * ${PA_RETRY_DELAY:-10}))
    done
    die "codesign failed"
}

# check <file> <runtime|plain>
check() { codesign -dvvv "$1" 2>&1 | python3 -B "$logic" signature "$team" "$2" || die "$(basename "$1") is signed wrongly"; }

sign_app() {
    local app="$1" path rights args
    python3 -B "$logic" order "$app" > "$work/order"
    while IFS=$'\t' read -r path rights; do
        args=(--options runtime)
        # Without the flag codesign writes no entitlements at all: those of
        # the ad-hoc build are not kept.
        if [ "$rights" != - ]; then
            # Comments out: the parser of codesign is not a full XML parser.
            python3 -B "$logic" entitlements "$rights" > "$work/rights.plist"
            args+=(--entitlements "$work/rights.plist")
        fi
        sign "${args[@]}" "$path"
        check "$path" runtime
    done < "$work/order"
    codesign --verify --deep --strict "$app" || die "the signature of the app does not verify"
}

notarize() {
    local file="$1" name id=""
    name="$(basename "$file")"
    local auth=(--key "$api_key" --key-id "$APPLE_API_KEY_ID" --issuer "$APPLE_API_ISSUER_ID")
    log "notarizing $name"
    # The status in the answer decides, not the exit code.
    xcrun notarytool submit "$file" "${auth[@]}" --wait --timeout 45m --output-format json > "$work/notary.json" || true
    if ! python3 -B "$logic" notary "$work/notary.json"; then
        id="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("id", ""))' "$work/notary.json" 2>/dev/null || true)"
        # Apple's list of what is wrong with which file; it has no secrets.
        [ -z "$id" ] || xcrun notarytool log "$id" "${auth[@]}" >&2 || true
        die "$name is not notarized"
    fi
}

# The ticket may reach Apple's servers a moment after the answer.
staple() {
    local try
    for try in 1 2 3 4 5; do
        if xcrun stapler staple -q "$1"; then
            xcrun stapler validate -q "$1" || die "the ticket of $(basename "$1") does not validate"
            return 0
        fi
        [ "$try" = 5 ] || sleep $((try * ${PA_RETRY_DELAY:-10}))
    done
    die "no notarization ticket for $(basename "$1")"
}

# gatekeeper <file> <spctl arguments>: the answer must name the notarization;
# with assessments switched off spctl accepts everything.
gatekeeper() {
    local file="$1" answer
    shift
    answer="$(spctl --assess -vv "$@" "$file" 2>&1)" || die "Gatekeeper refuses $(basename "$file"): $answer"
    case "$answer" in
        *"source=Notarized Developer ID"*) log "Gatekeeper accepts $(basename "$file")" ;;
        *) die "Gatekeeper does not see the notarization of $(basename "$file")" ;;
    esac
}

mkdir -p "$work/mnt" "$work/done"
for source in "$@"; do
    name="$(basename "$source")"
    [ -f "$source" ] || die "no $source"
    stage="$work/stage-$name"
    app="$stage/Kinolune.app"
    mkdir -p "$stage"
    hdiutil attach -quiet -readonly -nobrowse -mountpoint "$work/mnt" "$source"
    mounted="$work/mnt"
    ditto "$work/mnt/Kinolune.app" "$app"
    hdiutil detach -quiet "$mounted"
    mounted=""

    sed '1,2{/^SPDX-License-Identifier/d;/^$/d;}' "$here/README-macos-signed.txt" \
        > "$app/Contents/Resources/licenses/README-macos.txt"
    sign_app "$app"
    ditto -c -k --keepParent "$app" "$work/app-$name.zip"
    notarize "$work/app-$name.zip"
    staple "$app"

    ln -s /Applications "$stage/Applications"
    # As in package.sh, without the install notes: there is nothing to go around.
    dmg="$work/done/$name"
    hdiutil create -quiet -volname "Kinolune $version" -srcfolder "$stage" \
        -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$dmg"
    sign "$dmg"
    check "$dmg" plain
    notarize "$dmg"
    staple "$dmg"

    gatekeeper "$app" --type execute
    gatekeeper "$dmg" --type open --context context:primary-signature
done
# Only when every architecture is through.
for source in "$@"; do
    name="$(basename "$source")"
    mv "$work/done/$name" "$out/$name"
    log "$out/$name"
done
