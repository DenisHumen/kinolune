#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Shapes the egress of every running container of a compose project with
# tc netem (CI-012). The servers' images stay untouched: a short-lived
# helper container joins each server's network namespace with NET_ADMIN
# and replaces the root qdisc of its eth0. Only those namespaces change,
# never the host's interfaces. The helper is named "<container>-netem".
#
#   PA_NETEM="delay 30ms loss 1%" netem.sh <compose-project>
#
# Without PA_NETEM it does nothing, so the backend scripts call it always.
# The host needs the sch_netem module (`sudo modprobe sch_netem` on CI).
set -euo pipefail

project="${1:?usage: PA_NETEM='<netem args>' netem.sh <compose-project>}"
[ -n "${PA_NETEM:-}" ] || exit 0

ids="$(docker ps -q --filter "label=com.docker.compose.project=$project")"
if [ -z "$ids" ]; then
    echo "netem: no running containers in compose project $project" >&2
    exit 1
fi
for id in $ids; do
    name="$(docker inspect -f '{{.Name}}' "$id")"
    name="${name#/}"
    echo "netem: $name: $PA_NETEM" >&2
    # shellcheck disable=SC2016 # expanded inside the helper container
    docker run --rm --name "$name-netem" \
        --network "container:$id" --cap-add NET_ADMIN \
        -e PA_NETEM="$PA_NETEM" \
        alpine:3.22 \
        sh -c 'apk add --no-cache iproute2 iproute2-tc >/dev/null && tc qdisc replace dev eth0 root netem $PA_NETEM && tc qdisc show dev eth0' >&2
done
