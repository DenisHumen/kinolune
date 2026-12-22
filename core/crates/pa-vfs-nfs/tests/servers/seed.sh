# SPDX-License-Identifier: MPL-2.0
#
# Sourced by the server scripts: the exported tree in /srv/media,
# with links, a folder only its owner may read and one only user 1234 may.
export DEBIAN_FRONTEND=noninteractive
mkdir -p /srv/media /srv/krb
cp -r /data/. /srv/media/
cd /srv/media
mkdir -p links private owned many
ln -s ../контракт/sample.bin links/to-file
ln -s ../контракт/dir links/to-dir
ln -s /srv/media/контракт/dir/nested.txt links/absolute
ln -s nowhere links/dangling
echo secret >private/file.txt
chmod 700 private
echo mine >owned/file.txt
chown -R 1234:1234 owned
chmod 700 owned
(cd many && seq -f 'Episode %05g.mkv' 3000 | xargs -d '\n' touch)
# 64 MiB for reading in order.
openssl enc -aes-128-ctr -K 0123456789abcdef0123456789abcdef \
    -iv 00000000000000000000000000000000 -in /dev/zero 2>/dev/null |
    head -c 67108864 >big.bin
sha256sum big.bin | cut -d' ' -f1 >big.sha256
cd /
