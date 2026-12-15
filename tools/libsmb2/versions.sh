# SPDX-License-Identifier: MPL-2.0
#
# Pinned upstream source for the LGPL libsmb2 build (NET-002).
# The tarball is verified against its SHA-256 before use. Bumping the version
# means updating the version, URL and hash together in one commit.
#
# 7.0.0 (NET-026): new soname (libsmb2.so.7, libsmb2.7.dylib), a larger
# struct smb2_stat_64 and its own share-enumeration reply; DCE/RPC moved to
# the separate libdcerpc, which is not built. pa-smb2 still loads a system
# 6.x on Linux (sys.rs detects the ABI).

LIBSMB2_VERSION=7.0.0
LIBSMB2_URL="https://github.com/sahlberg/libsmb2/archive/refs/tags/libsmb2-${LIBSMB2_VERSION}.tar.gz"
LIBSMB2_SHA256=494c238c7b067781d5ceaa89bb588add88d3e6ad3733fb1f65d296ac23fc5590
# lib/ and include/ (the library) are LGPL-2.1-or-later; examples/, utils/
# and libdcerpc/ are BSD-2-Clause and are not built.
LIBSMB2_LICENSE="LGPL-2.1-or-later"

PA_SMB2_PACKAGES="libsmb2"
