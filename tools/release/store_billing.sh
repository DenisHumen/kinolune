#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# SUB-016: links the billing of a store into the next build of the app
# (docs/dev/store-purchases.md):
#
#   tools/release/store_billing.sh native        the App Store, StoreKit 2
#   tools/release/store_billing.sh revenuecat    the service RevenueCat
#   tools/release/store_billing.sh none          back to a build without one
#
# pub does not read `dependency_overrides` of pubspec.yaml next to
# pubspec_overrides.yaml, so they are copied into it. `flutter pub get` is the
# caller's: the store SDK is not in the lock file of the app.
set -euo pipefail
app="$(cd "$(dirname "$0")/../.." && pwd)/clients/flutter/app"
out="$app/pubspec_overrides.yaml"
case "${1:-}" in
  native|revenuecat) ;;
  none) rm -f "$out"; exit 0 ;;
  *) echo "usage: $0 native|revenuecat|none" >&2; exit 2 ;;
esac
test -f "$app/../packages/pa_store_billing_$1/pubspec.yaml"
{
  echo "# Written by tools/release/store_billing.sh; not for git."
  awk '/^dependency_overrides:/ { on = 1; print; next } on && /^[^ #]/ { on = 0 } on && NF' "$app/pubspec.yaml"
  printf '  pa_store_billing:\n    path: ../packages/pa_store_billing_%s\n' "$1"
} > "$out"
grep -q '^dependency_overrides:' "$out" || { rm -f "$out"; echo "no dependency_overrides in pubspec.yaml" >&2; exit 1; }
