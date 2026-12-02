#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Entry point of one ephemeral runner container (ADR-0196): prepare the warm
# cache volume, register with a short-lived registration token from the
# environment, run exactly one job, exit. The token is removed from the
# environment before the job starts.
set -euo pipefail

: "${KR_REPO_URL:?}" "${KR_RUNNER_NAME:?}" "${KR_LABELS:?}" "${npm_config_cache:?}"
token="${KR_REG_TOKEN:?}"
unset KR_REG_TOKEN

mkdir -p "$CARGO_HOME" "$RUSTUP_HOME" "$PUB_CACHE" "$GRADLE_USER_HOME" \
  "$RUNNER_TOOL_CACHE" "$npm_config_cache"

# Size guard: a cache over the limit is dropped and rebuilt (never grows
# without bound on a shared disk).
max_gb="${KR_CACHE_MAX_GB:-80}"
used_gb=$(( $(du -sk "$KR_CACHE" 2>/dev/null | cut -f1) / 1048576 ))
if [ "$used_gb" -gt "$max_gb" ]; then
  echo "cache ${used_gb} GiB > ${max_gb} GiB: clearing"
  find "$KR_CACHE" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
  mkdir -p "$CARGO_HOME" "$RUSTUP_HOME" "$PUB_CACHE" "$GRADLE_USER_HOME" \
    "$RUNNER_TOOL_CACHE" "$npm_config_cache"
fi

if [ ! -x "$CARGO_HOME/bin/rustup" ]; then
  rustup-init -y --no-modify-path --profile minimal --default-toolchain none >/dev/null
fi
if [ ! -d "$ANDROID_HOME/cmdline-tools/latest" ]; then
  mkdir -p "$ANDROID_HOME"
  cp -a /opt/android-seed/. "$ANDROID_HOME/"
fi

# Gradle/JVM do not read *_proxy variables.
if [ -n "${https_proxy:-}" ]; then
  hp="${https_proxy#*://}"; hp="${hp%/}"
  host="${hp%:*}"; port="${hp##*:}"
  props="$GRADLE_USER_HOME/gradle.properties"
  touch "$props"
  if ! grep -q '^# kinolune-runner proxy' "$props"; then
    {
      echo "# kinolune-runner proxy"
      for s in http https; do
        echo "systemProp.$s.proxyHost=$host"
        echo "systemProp.$s.proxyPort=$port"
        echo "systemProp.$s.nonProxyHosts=localhost|127.0.0.1"
      done
    } >>"$props"
  fi
fi

./config.sh --unattended --ephemeral --disableupdate --replace \
  --url "$KR_REPO_URL" --token "$token" \
  --name "$KR_RUNNER_NAME" --labels "$KR_LABELS" --work _work >/dev/null
unset token

exec ./run.sh
