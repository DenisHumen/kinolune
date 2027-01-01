# SPDX-License-Identifier: MPL-2.0
"""Checks a minisign signature with the standard library alone.

The release tools run where neither minisign nor rsign is installed (a Windows
runner, the owner's PC). Only public data goes in, so nothing here has to be
constant-time. Ed25519 as in RFC 8032.
"""

from __future__ import annotations

import base64
import binascii
import hashlib

P = 2**255 - 19
ORDER = 2**252 + 27742317777372353535851937790883648493
D = -121665 * pow(121666, P - 2, P) % P
ROOT = pow(2, (P - 1) // 4, P)


class BadSignature(ValueError):
    pass


def _add(a, b):
    c = (a[1] - a[0]) * (b[1] - b[0]) % P
    d = (a[1] + a[0]) * (b[1] + b[0]) % P
    e = 2 * a[3] * b[3] * D % P
    f = 2 * a[2] * b[2] % P
    w, x, y, z = d - c, f - e, f + e, d + c
    return w * x % P, y * z % P, x * y % P, w * z % P


def _times(n, point):
    total = (0, 1, 1, 0)
    while n:
        if n & 1:
            total = _add(total, point)
        point = _add(point, point)
        n >>= 1
    return total


def _point(raw: bytes):
    y = int.from_bytes(raw, "little")
    sign, y = y >> 255, y & (2**255 - 1)
    if y >= P:
        raise BadSignature("not a point of the curve")
    square = (y * y - 1) * pow(D * y * y + 1, P - 2, P) % P
    x = pow(square, (P + 3) // 8, P)
    if (x * x - square) % P:
        x = x * ROOT % P
    if (x * x - square) % P or (x == 0 and sign):
        raise BadSignature("not a point of the curve")
    if x & 1 != sign:
        x = P - x
    return x, y, 1, x * y % P


_BASE = _point((4 * pow(5, P - 2, P) % P).to_bytes(32, "little"))


def _ed25519(key: bytes, message: bytes, signature: bytes) -> bool:
    s = int.from_bytes(signature[32:], "little")
    if s >= ORDER:
        return False
    k = int.from_bytes(hashlib.sha512(signature[:32] + key + message).digest(), "little") % ORDER
    left, right = _times(s, _BASE), _add(_point(signature[:32]), _times(k, _point(key)))
    return not (left[0] * right[2] - right[0] * left[2]) % P and not (left[1] * right[2] - right[1] * left[2]) % P


def verify(public_key: str, data: bytes, minisig: str, name: str) -> None:
    """Raises [BadSignature] unless `minisig` signs `data` as the file `name`."""
    try:
        lines = minisig.splitlines()
        key, sig, whole = (base64.b64decode(x, validate=True) for x in (public_key, lines[1], lines[3]))
    except (IndexError, binascii.Error) as e:
        raise BadSignature("not a minisign signature") from e
    if len(key) != 42 or len(sig) != 74 or len(whole) != 64 or key[:2] != b"Ed":
        raise BadSignature("not a minisign signature")
    # `Ed` signs the file itself; the release key always signs its hash.
    if sig[:2] != b"ED":
        raise BadSignature("not a hashed signature")
    if sig[2:10] != key[2:10]:
        raise BadSignature("signed with another key")
    if not _ed25519(key[10:], hashlib.blake2b(data).digest(), sig[10:]):
        raise BadSignature("the file is not the signed one")
    prefix = "trusted comment: "
    if not lines[2].startswith(prefix):
        raise BadSignature("no trusted comment")
    comment = lines[2][len(prefix):]
    if not _ed25519(key[10:], sig[10:] + comment.encode(), whole):
        raise BadSignature("the trusted comment was changed")
    if f"file:{name}" not in comment.split("\t"):
        raise BadSignature(f"signed as another file, not {name}")
