#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Entry point of one ephemeral runner container (ADR-0197): prepare the warm
# cache volume, read a single-use just-in-time runner config from stdin (never
# from the container environment or command line, which other users of the
# host can see), run exactly one job, enforce the cache size limit, exit.
set -euo pipefail

: "${npm_config_cache:?}"

# The JIT config arrives as the first line on stdin (`docker run -i`).
cfg=""
IFS= read -r cfg || true
[ -n "$cfg" ] || { echo "no JIT runner config on stdin" >&2; exit 2; }
exec </dev/null

dirs=("$CARGO_HOME" "$RUSTUP_HOME" "$PUB_CACHE" "$GRADLE_USER_HOME" \
  "$RUNNER_TOOL_CACHE" "$npm_config_cache")

# Size guard: a cache over the limit is dropped and rebuilt (never grows
# without bound on a shared disk). Runs before and after the job.
size_guard() {
  local max_gb used_gb
  max_gb="${KR_CACHE_MAX_GB:-80}"
  used_gb=$(($(du -sk "$KR_CACHE" 2>/dev/null | cut -f1) / 1048576))
  if [ "$used_gb" -gt "$max_gb" ]; then
    echo "cache ${used_gb} GiB > ${max_gb} GiB: clearing"
    find "$KR_CACHE" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
  fi
}
size_guard
mkdir -p "${dirs[@]}"

# The cache volume is written by earlier jobs of the same tier: do not trust
# executables or init hooks in it. Reinstall the rustup binary and its
# proxies (cargo, rustc, …) from the image's checksummed rustup-init, drop
# Gradle init scripts and rewrite gradle.properties from scratch.
rustup-init -y --no-modify-path --profile minimal --default-toolchain none >/dev/null 2>&1
rm -rf "$GRADLE_USER_HOME/init.d" "$GRADLE_USER_HOME/init.gradle" \
  "$GRADLE_USER_HOME/init.gradle.kts" "$GRADLE_USER_HOME/gradle.properties"

# A job cancelled while subosito/flutter-action unpacked the SDK leaves a
# half-extracted tree, and the action skips the download when the directory
# exists: drop every Flutter SDK in the tool cache that is not a whole clone.
# The SDK is executable and, on self-hosted runners, is not restored from the
# GitHub cache any more (CI-014), so it persists between jobs of the tier:
# also drop a clone whose tracked files differ from its commit (an earlier
# job edited bin/flutter, flutter_tools, …). This does not cover bin/cache
# (the Dart SDK, ignored by git) or .git itself; see README.md, trust.
for d in "$RUNNER_TOOL_CACHE"/flutter/*/flutter; do
  [ -d "$d" ] || continue
  if [ ! -d "$d/.git" ] || [ ! -x "$d/bin/flutter" ]; then
    echo "dropping incomplete Flutter SDK ${d%/flutter}"
    rm -rf "${d%/flutter}"
  elif ! dirty=$(git -c safe.directory='*' -C "$d" status --porcelain \
    --untracked-files=no 2>/dev/null) || [ -n "$dirty" ]; then
    echo "dropping modified Flutter SDK ${d%/flutter}"
    rm -rf "${d%/flutter}"
  fi
done

if [ ! -d "$ANDROID_HOME/cmdline-tools/latest" ]; then
  mkdir -p "$ANDROID_HOME"
  cp -a /opt/android-seed/. "$ANDROID_HOME/"
fi
# Like the GitHub-hosted image: platform-tools installed and SDK licences
# accepted (sdkmanager does both), so Flutter finds the SDK and Gradle can
# fetch the NDK and platforms the build asks for. Uses the proxy from env.
if [ ! -d "$ANDROID_HOME/platform-tools" ]; then
  "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" platform-tools >/dev/null 2>&1 ||
    echo "warning: sdkmanager platform-tools failed" >&2
fi

# Gradle/JVM do not read *_proxy variables.
if [ -n "${https_proxy:-}" ]; then
  hp="${https_proxy#*://}"
  hp="${hp%/}"
  host="${hp%:*}"
  port="${hp##*:}"
  {
    echo "# kinolune-runner proxy (rewritten for every job)"
    for s in http https; do
      echo "systemProp.$s.proxyHost=$host"
      echo "systemProp.$s.proxyPort=$port"
      echo "systemProp.$s.nonProxyHosts=localhost|127.0.0.1"
    done
  } >"$GRADLE_USER_HOME/gradle.properties"
fi

# The runner reads ACTIONS_RUNNER_INPUT_* and removes it from its own
# environment; the variable is set for the child only.
rc=0
ACTIONS_RUNNER_INPUT_JITCONFIG="$cfg" ./run.sh || rc=$?
unset cfg
size_guard || true
exit "$rc"
