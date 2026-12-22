# SPDX-License-Identifier: MPL-2.0
# The system of the app tests in CI (.github/workflows/flutter.yml): golden
# images are drawn here only (docs/dev/testing.md §5). Started by run.sh.
FROM ubuntu:24.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
      ca-certificates curl git unzip xz-utils python3 nodejs build-essential clang cmake pkg-config libssl-dev >/dev/null \
 && rm -rf /var/lib/apt/lists/*
USER 1000:1000
ENV HOME=/home/ubuntu
WORKDIR /home/ubuntu
RUN curl -fsSL https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain none
ARG FLUTTER_VERSION
RUN git clone -q --depth 1 --branch "$FLUTTER_VERSION" https://github.com/flutter/flutter.git flutter \
 && flutter/bin/flutter precache --universal --no-android --no-ios --no-web >/dev/null \
 && flutter/bin/flutter config --no-analytics >/dev/null
ENV PATH=/home/ubuntu/flutter/bin:/home/ubuntu/.cargo/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
RUN mkdir -p /home/ubuntu/w/clients/flutter/app/.dart_tool/hooks_runner/shared/pa_core/build .pub-cache .cargo/registry
WORKDIR /home/ubuntu/w
