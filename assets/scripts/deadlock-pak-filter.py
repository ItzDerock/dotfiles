"""Copy the files of a mod pak that still match the installed game.

Compiled Source 2 resources keep their source's edit info in a RED2 or REDI
block. A mod that rewrites only the data keeps that block, so a file whose
block differs from the game's copy was built from an older source: mounting it
would undo the game's change. Those files, files without the block and files
the game no longer has are left out.

usage: deadlock-pak-filter GAME_DIR_VPK MOD_VPK OUTPUT_DIR
"""

import struct
import sys
from pathlib import Path, PurePosixPath

SIGNATURE = 0x55AA1234
EMBEDDED = 0x7FFF


class Pak:
    """A VPK v1/v2 directory file and its numbered archives."""

    def __init__(self, path, wanted=None):
        self.path = Path(path)
        self.data = self.path.read_bytes()
        signature, version, tree_size = struct.unpack_from("<III", self.data)
        if signature != SIGNATURE or version not in (1, 2):
            raise SystemExit(f"{path}: not a VPK directory file")
        pos = 12 if version == 1 else 28
        self.tree_end = pos + tree_size
        self.files = {}
        self.archives = {}
        while True:
            ext, pos = self._string(pos)
            if not ext:
                break
            while True:
                folder, pos = self._string(pos)
                if not folder:
                    break
                while True:
                    name, pos = self._string(pos)
                    if not name:
                        break
                    _, preload, archive, offset, length, _ = struct.unpack_from("<IHHIIH", self.data, pos)
                    pos += 18
                    full = name if folder == " " else f"{folder}/{name}"
                    if ext != " ":
                        full += f".{ext}"
                    if wanted is None or full in wanted:
                        self.files[full] = (pos, preload, archive, offset, length)
                    pos += preload

    def _string(self, pos):
        end = self.data.index(b"\0", pos)
        return self.data[pos:end].decode(), end + 1

    def read(self, name):
        pos, preload, archive, offset, length = self.files[name]
        data = self.data[pos:pos + preload]
        if not length:
            return data
        if archive == EMBEDDED:
            start = self.tree_end + offset
            return data + self.data[start:start + length]
        handle = self.archives.get(archive)
        if handle is None:
            stem = str(self.path).removesuffix("_dir.vpk")
            handle = self.archives[archive] = open(f"{stem}_{archive:03d}.vpk", "rb")
        handle.seek(offset)
        return data + handle.read(length)


def edit_info(resource):
    """Return the RED2 or REDI block of a compiled resource, or None."""
    if len(resource) < 16:
        return None
    block_offset, block_count = struct.unpack_from("<II", resource, 8)
    table = 8 + block_offset
    for index in range(block_count):
        entry = table + 12 * index
        if entry + 12 > len(resource):
            return None
        if resource[entry:entry + 4] in (b"RED2", b"REDI"):
            offset, size = struct.unpack_from("<II", resource, entry + 4)
            start = entry + 4 + offset
            return resource[start:start + size]
    return None


def main():
    if len(sys.argv) != 4:
        raise SystemExit(__doc__.rstrip())
    game_path, mod_path, out = sys.argv[1:]
    mod = Pak(mod_path)
    game = Pak(game_path, set(mod.files))
    kept, changed, missing = 0, [], 0
    for name in sorted(mod.files):
        parts = PurePosixPath(name).parts
        if name not in game.files or name.startswith("/") or ".." in parts:
            missing += 1
            continue
        data = mod.read(name)
        info = edit_info(data)
        if info is None or info != edit_info(game.read(name)):
            changed.append(name)
            continue
        target = Path(out, *parts)
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
        kept += 1
    print(f"{Path(mod_path).name}: {kept} kept, {len(changed)} changed in the game since, {missing} not in the game")
    for name in changed:
        print(f"  changed: {name}")


if __name__ == "__main__":
    main()
