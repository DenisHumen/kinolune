#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Entry point of the NFS-Ganesha test container.
set -eu
apt-get update -qq >/dev/null
DEBIAN_FRONTEND=noninteractive apt-get install -qq -y --no-install-recommends \
    nfs-ganesha nfs-ganesha-vfs rpcbind openssl >/dev/null 2>&1
. /etc/pa/seed.sh
mkdir -p /run/ganesha /var/lib/nfs/ganesha /run/rpcbind
# Ganesha does not start v3 without it. The tests take the ports directly:
# asking a port mapper is tested with the kernel server.
rpcbind -w
touch /run/pa-ready
exec ganesha.nfsd -F -L /dev/stderr -N NIV_EVENT -f /etc/pa/ganesha.conf
