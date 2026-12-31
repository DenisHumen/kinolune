#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# PKG-027: the Android App Bundle for Google Play: store flavor, our libmpv,
# libsmb2 and Media3 FFmpeg, the demo clips and the store's own billing.
#
#   play-bundle.sh <version name> <version code> [<out dir>]
#
# Writes <out>/kinolune-<version>-play.aab. Needs the Android SDK, JDK, Rust,
# Flutter, and the native libraries in place:
#   clients/flutter/app/tool/native_libs.sh fetch
# From the environment (docs/dev/google-play.md):
#   CARGO_PA_TMDB_API_KEY            required: without it there are no posters
#   CARGO_PA_*                       other project keys of the core
# and, all optional:
#   KINOLUNE_REVENUECAT_GOOGLE_KEY   public SDK key; without it nothing is sold
#   KINOLUNE_ACCOUNT_URL, KINOLUNE_PLUS_MODE, KINOLUNE_PLUS_TOKEN_KEYS,
#   KINOLUNE_TWITCH_CLIENT_ID, KINOLUNE_FCM_*   as in release-app.yml
#   PLAY_KEYSTORE_FILE, PLAY_KEY_ALIAS, PLAY_KEYSTORE_PASSWORD, PLAY_KEY_PASSWORD
#                                    the upload key; without it the bundle has
#                                    the debug signature and Google refuses it
#   BUNDLETOOL                       path of bundletool-all.jar: also writes
#                                    <out>/kinolune-<version>-play.apk (every
#                                    ABI, debug signature) to try it on a device
#                                    and runs the licence gate on it
#   PLAY_ABIS                        only these, such as android-x64: a quick
#                                    build for an emulator, never for Google
set -euo pipefail

die() { printf 'play-bundle.sh: error: %s\n' "$*" >&2; exit 1; }
log() { printf 'play-bundle.sh: %s\n' "$*" >&2; }

[ $# -ge 2 ] || { sed -n '4,28p' "$0" >&2; exit 2; }
version="$1" code="$2"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
out="${3:-$root/dist}"
app="$root/clients/flutter/app"
overrides="$app/pubspec_overrides.yaml"
[[ "$code" =~ ^[1-9][0-9]*$ ]] || die "the version code is a whole number: $code"
[ ! -e "$overrides" ] || die "$overrides is there already: a store build writes its own"
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
[ -d "$sdk/build-tools" ] || die "ANDROID_HOME is not an Android SDK"
if [ -z "${CARGO_PA_TMDB_API_KEY:-}" ]; then
    # DEC-008: the key is in the core, and nothing else tells that it is not.
    [ -n "${PLAY_ABIS:-}" ] || die "no CARGO_PA_TMDB_API_KEY: this app would find no posters"
    log "no CARGO_PA_TMDB_API_KEY: this app finds no posters"
fi
python3 "$root/tools/demo/clips.py" check --require || die "run: python3 tools/demo/clips.py fetch"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
work="$(mktemp -d)"
cp "$app/pubspec.lock" "$work/pubspec.lock"
# The checkout is as it was: the lock file of the store build has the store SDK.
trap 'rm -f "$overrides"; cp "$work/pubspec.lock" "$app/pubspec.lock"; rm -rf "$work"' EXIT

# pub does not read `dependency_overrides` of pubspec.yaml next to this file.
{
    echo "# Written by packaging/app/android/play-bundle.sh"
    awk '/^dependency_overrides:/ { on = 1; print; next } on && /^[^ #]/ { on = 0 } on && NF' "$app/pubspec.yaml"
    printf '  pa_store_billing:\n    path: ../packages/pa_store_billing_revenuecat\n'
} > "$overrides"
grep -q '^dependency_overrides:' "$overrides" || die "no dependency_overrides in pubspec.yaml"

defines=(--dart-define=KINOLUNE_FLAVOR=store "--dart-define=KINOLUNE_VERSION=$version" "--dart-define=KINOLUNE_BUILD_NUMBER=$code")
for v in KINOLUNE_REVENUECAT_GOOGLE_KEY KINOLUNE_ACCOUNT_URL KINOLUNE_PLUS_MODE KINOLUNE_PLUS_TOKEN_KEYS KINOLUNE_TWITCH_CLIENT_ID \
    KINOLUNE_FCM_API_KEY KINOLUNE_FCM_APP_ID KINOLUNE_FCM_PROJECT_ID KINOLUNE_FCM_SENDER_ID; do
    if [ -n "${!v:-}" ]; then defines+=("--dart-define=$v=${!v}"); else log "no $v"; fi
done

cd "$app"
export KINOLUNE_FLAVOR=store CARGO_KINOLUNE_FLAVOR=store
# Flutter and Gradle do not see that a project key changed and take the core of the last build. Cargo sees it,
# so only what they remember goes away.
rm -rf .dart_tool/flutter_build .dart_tool/hooks_runner/pa_core build/app/intermediates/flutter
flutter pub get
flutter build appbundle --release --build-name "$version" --build-number "$code" \
    --target-platform "${PLAY_ABIS:-android-arm,android-arm64,android-x64}" "${defines[@]}"
aab="$out/kinolune-$version-play.aab"
cp build/app/outputs/bundle/release/app-release.aab "$aab"

if [ -n "${CARGO_PA_TMDB_API_KEY:-}" ]; then
    while read -r lib; do
        unzip -p "$aab" "$lib" > "$work/core.so"
        grep -aqF -f <(printf '%s' "$CARGO_PA_TMDB_API_KEY") "$work/core.so" || die "$lib is without the TMDB key"
    done < <(unzip -Z1 "$aab" 'base/lib/*/libpa_frb.so')
fi

if [ -n "${PLAY_ABIS:-}" ]; then
    log "only for $PLAY_ABIS: not a bundle for Google Play"
else
    "$root/packaging/app/android/check-play-bundle.sh" "$aab"
fi

if [ -n "${BUNDLETOOL:-}" ]; then
    aapt2="$(find "$sdk/build-tools" -mindepth 2 -maxdepth 2 -name aapt2 | sort -V | tail -n1)"
    java -jar "$BUNDLETOOL" validate --bundle="$aab" > /dev/null
    java -jar "$BUNDLETOOL" build-apks --mode=universal --aapt2="$aapt2" --bundle="$aab" --output="$work/all.apks"
    unzip -p "$work/all.apks" universal.apk > "$out/kinolune-$version-play.apk"
    "$root/packaging/app/android/check-native-licences.sh" "$out/native-licences.md" "$out/kinolune-$version-play.apk"
fi

if [ -n "${PLAY_KEYSTORE_FILE:-}" ] && [ -z "${PLAY_ABIS:-}" ]; then
    : "${PLAY_KEY_ALIAS:?}" "${PLAY_KEYSTORE_PASSWORD:?}"
    export PLAY_KEYSTORE_PASSWORD PLAY_KEY_PASSWORD="${PLAY_KEY_PASSWORD:-$PLAY_KEYSTORE_PASSWORD}"
    # The debug signature goes, or Play sees two signers.
    zip -q -d "$aab" 'META-INF/*.SF' 'META-INF/*.RSA' 'META-INF/*.DSA' 'META-INF/*.EC' 'META-INF/MANIFEST.MF' || true
    jarsigner -keystore "$PLAY_KEYSTORE_FILE" -storepass:env PLAY_KEYSTORE_PASSWORD -keypass:env PLAY_KEY_PASSWORD \
        -sigalg SHA256withRSA -digestalg SHA-256 "$aab" "$PLAY_KEY_ALIAS" > /dev/null
    grep -q 'jar verified' <<< "$(jarsigner -verify "$aab")" || die "the bundle is not signed"
    log "signed with the upload key"
else
    log "the signature is a debug one: a build to look at, Google Play does not take it"
fi
ls -l "$out" >&2
