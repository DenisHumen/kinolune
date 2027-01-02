# SPDX-License-Identifier: MPL-2.0
#
# Ephemeral self-hosted GitHub Actions runner for TRUSTED CI only (ADR-0197).
# One container = one job (--ephemeral), then it is destroyed. No sudo, no
# Docker CLI, no privileges; the supervisor (supervisor.sh) adds the network
# and resource limits. Toolchains that change often (Rust toolchain, Flutter,
# JDK from setup-java, Node from setup-node, NDK) install themselves on first
# use into the per-slot cache volume and are warm afterwards.

# Official runner image, pinned by version and digest (Ubuntu 24.04).
ARG RUNNER_IMAGE=ghcr.io/actions/actions-runner:2.338.2@sha256:6d0b2d80d80f143f77dcb676e50920100bbb547e39e883454d57f45ab8c31300
FROM ${RUNNER_IMAGE}

ARG RUSTUP_VERSION=1.29.3
ARG RUSTUP_SHA256=b1c8cb14e30889e7e2999e6b69e62d9e9b9ffc0f4df8180564d306d9680e6c55
ARG GH_VERSION=2.108.0
ARG GH_SHA256=09e70fd99387e52be0194131aafbac111d3404970ccc0a936f77654bba5f691e
ARG REUSE_VERSION=6.3.0
ARG ANDROID_CMDLINE_TOOLS=16111833
ARG ANDROID_CMDLINE_TOOLS_SHA256=0877a1d048fe4a24efe2eff536ca4223f7adeb58648bb81909d33c446918cfa8

USER root
SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

# No ffmpeg binary: like on GitHub-hosted images, tests that need one skip
# (server/tests/transcode.rs would otherwise run against Ubuntu's FFmpeg).
# Build dependencies the workflows install with `sudo apt-get install` on
# GitHub-hosted runners. Inside this image `sudo` is a shim (sudo-shim.sh)
# that accepts such a line only when every package is already here.
RUN apt-get update -qq \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
      build-essential clang cmake ninja-build pkg-config nasm musl-tools \
      git git-lfs curl ca-certificates jq unzip zip xz-utils file gnupg rsync \
      python3 python3-yaml python3-venv openjdk-17-jdk-headless \
      libgtk-3-dev liblzma-dev libstdc++-12-dev libmpv-dev libsecret-1-dev libasound2-dev \
      libpam0g-dev libva2 libva-drm2 libdrm2 libegl1 libpulse0 libasound2t64 \
      libfontconfig1 fonts-dejavu-core xvfb dbus dbus-daemon gnome-keyring \
      sway grim rpm createrepo-c patchelf \
 && SUDO_FORCE_REMOVE=yes apt-get purge -y -qq sudo \
 && rm -rf /var/lib/apt/lists/* /usr/bin/docker /usr/local/bin/docker* \
 && { gpasswd -d runner sudo >/dev/null 2>&1 || true; } \
 && { gpasswd -d runner docker >/dev/null 2>&1 || true; } \
 && ! id -nG runner | grep -qwE 'sudo|docker'

# rustup-init (pinned + checksum). The toolchain itself comes from the repo's
# rust-toolchain.toml on first cargo call and is kept in the cache volume.
RUN curl -fsSLo /usr/local/bin/rustup-init \
      "https://static.rust-lang.org/rustup/archive/${RUSTUP_VERSION}/x86_64-unknown-linux-gnu/rustup-init" \
 && echo "${RUSTUP_SHA256}  /usr/local/bin/rustup-init" | sha256sum -c - \
 && chmod 0755 /usr/local/bin/rustup-init

# For the quick checks of pull requests (CI-023): gh asks GitHub with the
# read-only token of the job, reuse replaces the container of its action.
RUN curl -fsSLo /tmp/gh.tar.gz \
      "https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_linux_amd64.tar.gz" \
 && echo "${GH_SHA256}  /tmp/gh.tar.gz" | sha256sum -c - \
 && tar -xzf /tmp/gh.tar.gz -C /usr/local/bin --strip-components=2 "gh_${GH_VERSION}_linux_amd64/bin/gh" \
 && rm /tmp/gh.tar.gz \
 && python3 -m venv /opt/reuse \
 && /opt/reuse/bin/pip install --no-cache-dir --quiet "reuse[charset-normalizer]==${REUSE_VERSION}" \
 && ln -s /opt/reuse/bin/reuse /usr/local/bin/reuse

# Android command-line tools as a seed; entrypoint.sh copies them into the
# cache volume once, where sdkmanager adds the NDK and platforms.
RUN curl -fsSLo /tmp/clt.zip \
      "https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_CMDLINE_TOOLS}_latest.zip" \
 && echo "${ANDROID_CMDLINE_TOOLS_SHA256}  /tmp/clt.zip" | sha256sum -c - \
 && mkdir -p /opt/android-seed/cmdline-tools \
 && unzip -q /tmp/clt.zip -d /opt/android-seed/cmdline-tools \
 && mv /opt/android-seed/cmdline-tools/cmdline-tools /opt/android-seed/cmdline-tools/latest \
 && rm /tmp/clt.zip

# Mount point of the cache volume: a new named volume takes this owner.
RUN install -d -o runner -g runner /home/runner/cache

COPY --chmod=0755 sudo-shim.sh /usr/local/bin/sudo
COPY --chmod=0755 entrypoint.sh /usr/local/bin/kinolune-runner-entrypoint
# Trust boundary: root-owned hook that refuses every untrusted job before its
# first step (forks, foreign events, dependency bots, wrong tier).
COPY --chmod=0755 job-guard.sh /usr/local/bin/kinolune-job-guard.sh
RUN chown root:root /usr/local/bin/kinolune-job-guard.sh /usr/local/bin/kinolune-runner-entrypoint /usr/local/bin/sudo \
 && chown -R root:root /home/runner/bin /home/runner/externals \
 && find /home/runner -maxdepth 1 -type f -name '*.sh' -exec chown root:root {} +

# Debug builds with line tables only and no incremental state: a fresh
# container never reuses incremental data, and full debuginfo makes every
# Rust target directory several times larger on the shared disk.
ENV KR_CACHE=/home/runner/cache \
    ACTIONS_RUNNER_HOOK_JOB_STARTED=/usr/local/bin/kinolune-job-guard.sh
ENV CARGO_HOME=${KR_CACHE}/cargo \
    RUSTUP_HOME=${KR_CACHE}/rustup \
    PUB_CACHE=${KR_CACHE}/pub \
    GRADLE_USER_HOME=${KR_CACHE}/gradle \
    ANDROID_HOME=${KR_CACHE}/android-sdk \
    ANDROID_SDK_ROOT=${KR_CACHE}/android-sdk \
    RUNNER_TOOL_CACHE=${KR_CACHE}/toolcache \
    AGENT_TOOLSDIRECTORY=${KR_CACHE}/toolcache \
    npm_config_cache=${KR_CACHE}/npm \
    JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64 \
    ImageOS=ubuntu24 \
    NODE_USE_ENV_PROXY=1 \
    CARGO_INCREMENTAL=0 \
    CARGO_PROFILE_DEV_DEBUG=line-tables-only \
    CARGO_PROFILE_TEST_DEBUG=line-tables-only \
    PATH=/home/runner/cache/cargo/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

USER runner
WORKDIR /home/runner
ENTRYPOINT ["/usr/local/bin/kinolune-runner-entrypoint"]
