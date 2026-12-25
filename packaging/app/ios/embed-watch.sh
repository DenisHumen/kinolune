#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# EXT-002 (ADR-NNNN «watch remote»): puts the built watch app into the built
# iPhone app, where Xcode would put it (Runner.app/Watch). A step after the
# build and before signing: Runner.xcodeproj has no watch target, because
# with one `flutter build ios --simulator` stops without a device id.
#
#   embed-watch.sh <Runner.app> <WatchApp.app>
#
# The watch app and its widget (EXT-003, PlugIns/WatchNow.appex) get the
# version of the iPhone app: the App Store asks for the same one. Sign from
# the inside out: WatchNow.appex, WatchApp.app, then Runner.app.
set -euo pipefail

die() { printf 'embed-watch.sh: error: %s\n' "$*" >&2; exit 1; }

[ $# = 2 ] || { sed -n '4,13p' "$0"; exit 2; }
[ "$(uname -s)" = Darwin ] || die "needs macOS with Xcode"
phone="${1%/}" watch="${2%/}"
plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Info.plist" 2>/dev/null; }

phone_id=$(plist "$phone" CFBundleIdentifier) || die "no app at $phone"
watch_id=$(plist "$watch" CFBundleIdentifier) || die "no app at $watch"
[ "$(plist "$watch" WKCompanionAppBundleIdentifier)" = "$phone_id" ] ||
  die "$watch_id is not the watch app of $phone_id"
case "$watch_id" in "$phone_id".*) ;; *) die "$watch_id has to start with $phone_id." ;; esac
# A simulator slice in a device app (or the other way round) does not install.
case "$(plist "$phone" DTPlatformName)/$(plist "$watch" DTPlatformName)" in
  iphoneos/watchos | iphonesimulator/watchsimulator) ;;
  *) die "$phone and $watch are built for different platforms" ;;
esac

out="$phone/Watch/$(basename "$watch")"
rm -rf "$out"
mkdir -p "$phone/Watch"
ditto "$watch" "$out"
[ -d "$out/PlugIns/WatchNow.appex" ] || die "no PlugIns/WatchNow.appex in $watch"
for key in CFBundleShortVersionString CFBundleVersion; do
  version=$(plist "$phone" "$key") || die "no $key in $phone"
  for bundle in "$out" "$out"/PlugIns/*.appex; do
    /usr/libexec/PlistBuddy -c "Set :$key $version" "$bundle/Info.plist"
  done
done
printf 'embed-watch.sh: %s %s in %s\n' "$watch_id" "$(plist "$out" CFBundleShortVersionString)" "$out" >&2
