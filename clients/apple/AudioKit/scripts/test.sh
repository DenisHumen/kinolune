#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# MUS-016: XCTest of AlphaAudioKit on macOS (libmpv from MPVLGPL in audio
# mode, the sample-level gapless check), then the licence check of the
# manifest and of the linked binaries.
#
# Usage: clients/apple/AudioKit/scripts/test.sh
# PA_GAPLESS_FFMPEG (default: ffmpeg on PATH) enables the encoded albums and
# the ReplayGain tag test; PA_REQUIRE_MEDIA=1 (CI) fails instead of skipping
# them without ffmpeg. PA_LICENSE_PROFILE=store runs the licence gate in the
# release profile. Needs the MPVLGPL xcframeworks
# (clients/apple/MPVLGPL/scripts/make-xcframeworks.sh).

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
pkg="$(cd "$here/.." && pwd)"
repo="$(cd "$pkg/../../.." && pwd)"
license="$repo/clients/apple/AlphaPlayerKit/scripts/check-license.sh"

profile=()
[ "${PA_LICENSE_PROFILE:-dev}" = store ] && profile=(--store)
"$license" manifest ${profile[@]+"${profile[@]}"} "$pkg/Package.swift"

export PA_GAPLESS_FFMPEG="${PA_GAPLESS_FFMPEG:-$(command -v ffmpeg || true)}"
export PA_REQUIRE_MEDIA="${PA_REQUIRE_MEDIA:-}"
derived="${PA_DERIVED_DATA:-$repo/target/alphaaudiokit-macos}"

cd "$pkg"
scheme=AlphaAudioKit
xcodebuild -list | grep -qx '[[:space:]]*AlphaAudioKit-Package' && scheme=AlphaAudioKit-Package
args=(-scheme "$scheme" -destination platform=macOS -derivedDataPath "$derived" -skipPackagePluginValidation)
[ -n "${PA_SPM_CACHE:-}" ] && args+=(-clonedSourcePackagesDirPath "$PA_SPM_CACHE")
xcodebuild test "${args[@]}"

"$license" binary ${profile[@]+"${profile[@]}"} "$derived/Build/Products"
