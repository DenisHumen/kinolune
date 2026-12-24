#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Signs an unsigned App Store archive and sends it to TestFlight (PKG-012).
#
#   testflight.sh profiles <signing dir> <ios|tvos>
#   testflight.sh upload   <signing dir> <ios|tvos> <App.xcarchive>
#
# <signing dir> comes from keychain.sh create "Apple Distribution". The
# provisioning profiles, .mobileprovision in base64, are in the environment
# under the names of STORE_CODE (tools/release/apple_signing.py), the API key
# in APPLE_API_KEY_ID and APPLE_API_ISSUER_ID.
#
# profiles only checks that every profile fits its bundle and the certificate.
# upload also signs, exports the .ipa, reads back what was signed, and sends
# exactly that file. The archive was built in a job without secrets, so
# neither packages of others nor build scripts ever run next to the keys.
set -euo pipefail
umask 077

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
logic="$here/../../../tools/release/apple_signing.py"

die() { printf '::error::testflight.sh: %s\n' "$*" >&2; exit 1; }
log() { printf 'testflight.sh: %s\n' "$*" >&2; }
logic() { python3 -B "$logic" "$@"; }

[ $# -ge 3 ] || die "usage: testflight.sh profiles|upload <signing dir> <ios|tvos> [<App.xcarchive>]"
command="$1"
signing="$2"
platform="$3"
[ -f "$signing/identity.env" ] || die "no certificate in $signing"
identity="$(sed -n 's/^IDENTITY=//p' "$signing/identity.env")"
team="$(sed -n 's/^TEAM_ID=//p' "$signing/identity.env")"

# The folder of Xcode 16 and newer, and the one before it.
profile_dirs=("$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" "$HOME/Library/MobileDevice/Provisioning Profiles")
installed=()
work="$(mktemp -d)"
cleanup() {
    local file
    for file in ${installed[@]+"${installed[@]}"}; do rm -f "${file:?}"; done
    rm -rf "${work:?}"
}
trap cleanup EXIT

pairs=()
# read_profiles <check|install>: fills pairs with <bundle id>=<uuid>.
read_profiles() {
    local bundle_id path secret file uuid folder
    logic store-code "$platform" > "$work/code"
    while IFS=$'\t' read -r bundle_id path secret; do
        file="$work/$bundle_id.mobileprovision"
        [ -n "${!secret:-}" ] || die "$secret is empty"
        printf '%s' "${!secret}" | tr -d '\r\n' | openssl base64 -d -A > "$file" || true
        [ -s "$file" ] || die "$secret is not base64"
        security cms -D -i "$file" > "$work/profile.plist" 2>/dev/null || die "$secret is not a provisioning profile"
        uuid="$(logic profile "$platform" "$bundle_id" "$team" < "$work/profile.plist")" || die "$secret does not fit"
        pairs+=("$bundle_id=$uuid")
        [ "$1" = install ] || continue
        for folder in "${profile_dirs[@]}"; do
            mkdir -p "$folder"
            [ ! -e "$folder/$uuid.mobileprovision" ] || continue
            cp "$file" "$folder/$uuid.mobileprovision"
            installed+=("$folder/$uuid.mobileprovision")
        done
    done < "$work/code"
    log "$platform: ${#pairs[@]} provisioning profiles fit"
}

# The export takes the rights of the app from its signature and the archive
# has none: an ad-hoc signature brings them in. The export replaces it.
sign_ad_hoc() {
    local app="$1" path bundle_id
    logic store-order "$app" > "$work/order"
    while IFS=$'\t' read -r path bundle_id; do
        if [ "$bundle_id" = - ]; then
            codesign --force --sign - --timestamp=none "$path"
        else
            logic store-entitlements "$bundle_id" "$team" > "$work/rights.plist"
            codesign --force --sign - --timestamp=none --entitlements "$work/rights.plist" "$path"
        fi
    done < "$work/order"
}

upload() {
    local archive="$1" apps app ipas ipa bundle_id path secret type
    : "${APPLE_API_KEY_ID:?}" "${APPLE_API_ISSUER_ID:?}"
    [ -f "$signing/AuthKey_$APPLE_API_KEY_ID.p8" ] || die "no API key in $signing"
    apps=("$archive"/Products/Applications/*.app)
    [ ${#apps[@]} -eq 1 ] && [ -d "${apps[0]}" ] || die "the archive must hold one app"
    app="${apps[0]}"
    logic code "$platform" "$app" || die "the archive has other bundles than expected"

    read_profiles install
    sign_ad_hoc "$app"
    logic export-options "$platform" "$team" "${pairs[@]}" > "$work/ExportOptions.plist"
    xcodebuild -exportArchive -archivePath "$archive" -exportPath "$work/export" \
        -exportOptionsPlist "$work/ExportOptions.plist" -quiet
    ipas=("$work"/export/*.ipa)
    [ ${#ipas[@]} -eq 1 ] && [ -f "${ipas[0]}" ] || die "the export made no .ipa"
    ipa="${ipas[0]}"

    # What was really signed, not what was asked for.
    ditto -x -k "$ipa" "$work/ipa"
    apps=("$work"/ipa/Payload/*.app)
    [ -d "${apps[0]}" ] || die "no app in the .ipa"
    app="${apps[0]}"
    logic code "$platform" "$app" || die "the .ipa has other bundles than the archive"
    codesign --verify --deep --strict "$app" || die "the signature in the .ipa does not verify"
    while IFS=$'\t' read -r bundle_id path secret; do
        codesign -d --entitlements - --xml "$app/$path" 2>/dev/null | logic store-signature "$bundle_id" "$team" \
            || die "$bundle_id is signed wrongly"
    done < "$work/code"

    type=ios
    [ "$platform" != tvos ] || type=appletvos
    log "uploading $(basename "$ipa")"
    # altool finds AuthKey_<id>.p8 by this folder: the key is no argument.
    # Errors can come with exit code 0, so the answer is read as well.
    API_PRIVATE_KEYS_DIR="$signing" xcrun altool --upload-app -f "$ipa" -t "$type" \
        --apiKey "$APPLE_API_KEY_ID" --apiIssuer "$APPLE_API_ISSUER_ID" --output-format json > "$work/upload.json" \
        || { logic upload "$work/upload.json" || true; die "the upload failed"; }
    logic upload "$work/upload.json" || die "the upload failed"
    log "uploaded; App Store Connect shows the build in TestFlight after processing"
}

[ "$identity" ] && [ "$team" ] || die "no certificate in $signing"
case "$command" in
    profiles) read_profiles check ;;
    upload) [ $# -eq 4 ] || die "upload needs the archive"; upload "$4" ;;
    *) die "unknown command: $command" ;;
esac
