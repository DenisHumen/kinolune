#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Entry point of the Linux kernel NFS server's test container. The host has
# loaded the `nfsd` module.
set -eu
apt-get update -qq >/dev/null
DEBIAN_FRONTEND=noninteractive apt-get install -qq -y --no-install-recommends \
    nfs-kernel-server rpcbind openssl >/dev/null 2>&1
. /etc/pa/seed.sh
mountpoint -q /proc/fs/nfsd || mount -t nfsd nfsd /proc/fs/nfsd
# The v4 root is `/`, which cannot be exported from a container's overlayfs:
# the server takes the tmpfs at /srv for its root.
mkdir -p /srv/root/srv /run/rpcbind /run/sendsigs.omit.d
mv /srv/media /srv/root/srv/
mount --bind /srv/root /srv/root
printf '[exports]\nrootdir=/srv/root\n' >/etc/nfs.conf
rpcbind -w
echo '/srv/media *(ro,insecure,no_subtree_check,fsid=1)' >/etc/exports
exportfs -ra
rpc.nfsd --port 18659 --tcp --no-udp 16
stop() { rpc.nfsd 0; exportfs -ua; exit 0; }
trap stop TERM INT
rpc.mountd --foreground --port 18658 &
touch /run/pa-ready
wait
