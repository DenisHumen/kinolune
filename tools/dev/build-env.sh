# SPDX-License-Identifier: MPL-2.0
# shellcheck shell=bash
# Source this on a shared build machine before cargo or flutter test:
#
#   . tools/dev/build-env.sh
#
# - sccache with one cache for every checkout of the user (SCCACHE_DIR,
#   capped by SCCACHE_CACHE_SIZE), so a fresh task directory does not
#   rebuild all crates.io dependencies from scratch. Workspace crates are
#   built incrementally (sccache skips those) and stay per checkout.
# - The wrapper is also set as CARGO_BUILD_RUSTC_WRAPPER with an absolute
#   path: the Flutter native-assets hook (pa_core/hook/build.dart) passes
#   CARGO_* variables to cargo but drops SCCACHE_* ones (ADR-0041), so the
#   server is started here with the cache settings and the hook's cargo
#   talks to it.
# - KINOLUNE_JOBS: the parallelism budget for one agent (default 16).
#
# Everything is optional: without sccache or cargo-nextest the variables are
# simply not set and the scripts fall back to plain cargo. Install both
# without sudo: tools/dev/install-build-tools.sh.

export KINOLUNE_JOBS=${KINOLUNE_JOBS:-16}
export CARGO_BUILD_JOBS=${CARGO_BUILD_JOBS:-$KINOLUNE_JOBS}
case ":$PATH:" in *":$HOME/.cargo/bin:"*) ;; *) export PATH="$HOME/.cargo/bin:$PATH" ;; esac

if _kl_sccache=$(command -v sccache 2>/dev/null) && [ -z "${KINOLUNE_NO_SCCACHE:-}" ]; then
  export SCCACHE_DIR=${SCCACHE_DIR:-$HOME/.cache/kinolune-sccache}
  export SCCACHE_CACHE_SIZE=${SCCACHE_CACHE_SIZE:-80G}
  # Keep one server alive for all agents of this user; it owns the cache dir.
  export SCCACHE_IDLE_TIMEOUT=${SCCACHE_IDLE_TIMEOUT:-0}
  export RUSTC_WRAPPER=$_kl_sccache
  export CARGO_BUILD_RUSTC_WRAPPER=$_kl_sccache
  "$_kl_sccache" --start-server >/dev/null 2>&1 || true
fi
unset _kl_sccache
