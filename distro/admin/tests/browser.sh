#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Sourced by vm-ui-e2e.sh and tests/vm-install.sh: a film made for the test, and
# browser FILE, which runs a scenario of this folder in Chromium.
# Needs ADMIN_TESTS, OUT (the folder for pictures) and UI_URL, UI_USER, UI_PASS, UI_MEDIA.
# The image carries the browsers; the Python package (same version) is installed per run.
PLAYWRIGHT_VERSION="${PLAYWRIGHT_VERSION:-1.49.1}"
PLAYWRIGHT_IMAGE="${PLAYWRIGHT_IMAGE:-mcr.microsoft.com/playwright/python:v${PLAYWRIGHT_VERSION}-noble}"
FILM="Nosferatu (1922).mkv"
"${ENGINE}" run --rm -v "${OUT}:/out" registry.fedoraproject.org/fedora:45 sh -c "
    dnf -yq install ffmpeg-free >/dev/null 2>&1 &&
    ffmpeg -nostdin -v error -f lavfi -i testsrc2=size=1280x720:rate=25 -f lavfi -i sine=440 \
        -t 60 -c:v mpeg4 -b:v 3M -c:a ac3 '/out/${FILM}' && chmod 0644 '/out/${FILM}'" ||
    die "the test film was not made"

browser() {
    if [[ -n "${PLAYWRIGHT_RUN:-}" ]]; then
        UI_OUT="${OUT}" UI_FILM="${OUT}/${FILM}" ${PLAYWRIGHT_RUN} "${ADMIN_TESTS}/$1"
    else
        "${ENGINE}" run --rm --network host --init --ipc host --user "$(id -u):$(id -g)" \
            --name "${CONTAINER_PREFIX:-pa-test}-ui-e2e-browser" \
            -e UI_URL -e UI_USER -e UI_PASS -e UI_V1 -e UI_V2 -e UI_MEDIA -e UI_FILM_LANG \
            -e UI_OUT=/out -e UI_ONE_DISK -e UI_POSTERS -e UI_FILM="/out/${FILM}" -e HOME=/tmp \
            -v "${ADMIN_TESTS}:/t:ro" -v "${OUT}:/out" \
            "${PLAYWRIGHT_IMAGE}" sh -c "pip install -q --disable-pip-version-check --target /tmp/pw \
                'playwright==${PLAYWRIGHT_VERSION}' && PYTHONPATH=/tmp/pw python3 /t/$1"
    fi
}

