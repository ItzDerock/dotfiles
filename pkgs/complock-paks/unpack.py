"""Inflate CompLock's raw-deflate paks and check them against their URL tokens.

usage: unpack.py OUT_DIR (ROLE SOURCE TOKEN)...
"""

import hashlib
import sys
import zlib

out, *args = sys.argv[1:]
if not args or len(args) % 3:
    raise SystemExit(__doc__.rstrip())
for role, source, token in zip(args[::3], args[1::3], args[2::3]):
    with open(source, "rb") as f:
        data = zlib.decompress(f.read(), -15)
    if data[:4] != b"\x34\x12\xaa\x55":
        raise SystemExit(f"{source}: not a VPK")
    if not hashlib.sha256(data).hexdigest().startswith(token):
        raise SystemExit(f"{source}: SHA-256 does not start with {token}")
    with open(f"{out}/{role}.vpk", "wb") as f:
        f.write(data)
