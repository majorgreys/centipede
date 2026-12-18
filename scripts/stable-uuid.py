#!/usr/bin/python3 -I
"""Give a Mach-O binary an LC_UUID that does not change from build to build.

    scripts/stable-uuid.py <name> <binary> [<binary> ...]

macOS enforces the Local Network grant by the UUID of an app's main
executable, not by its signature: the permission is saved under the bundle id,
but it is applied to the UUIDs the app had when the user last flipped the
switch. The linker derives LC_UUID from the binary's content, so every build
gets a new one, and an app with a new one is denied ("local_network_denied",
URLError -1009) until the user turns the switch in System Settings off and on
again. Signing with a stable identity does not help.

This rewrites LC_UUID to uuid5(<name>/<cpu type>) in every slice, so each
build is the same program as far as that policy goes. It must run before
code signing. Missing paths are skipped (a dSYM that this build did not
produce). Running it twice is a no-op.

The price: crash logs and dSYMs of different builds can no longer be told
apart by UUID.
"""
import os
import struct
import sys
import uuid

FAT_MAGIC, FAT_MAGIC_64 = 0xCAFEBABE, 0xCAFEBABF
MH_MAGIC_64 = 0xFEEDFACF
LC_UUID = 0x1B
NAMESPACE = uuid.UUID("7d1a37c4-0b5e-4a56-9d0c-6f1f3a2e8b11")


def slice_offsets(data):
    magic = struct.unpack_from(">I", data, 0)[0]
    if magic == FAT_MAGIC:
        count = struct.unpack_from(">I", data, 4)[0]
        return [struct.unpack_from(">I", data, 8 + i * 20 + 8)[0] for i in range(count)]
    if magic == FAT_MAGIC_64:
        count = struct.unpack_from(">I", data, 4)[0]
        return [struct.unpack_from(">Q", data, 8 + i * 32 + 8)[0] for i in range(count)]
    return [0]


def stabilize(path, name):
    with open(path, "rb") as f:
        data = bytearray(f.read())
    changed = False
    for off in slice_offsets(data):
        magic, cputype = struct.unpack_from("<Ii", data, off)
        if magic != MH_MAGIC_64:
            sys.exit(f"stable-uuid: {path}: not a 64-bit Mach-O slice at offset {off}")
        ncmds = struct.unpack_from("<I", data, off + 16)[0]
        cmd_off = off + 32
        found = False
        for _ in range(ncmds):
            cmd, size = struct.unpack_from("<II", data, cmd_off)
            if cmd == LC_UUID:
                want = uuid.uuid5(NAMESPACE, f"{name}/{cputype}").bytes
                if bytes(data[cmd_off + 8:cmd_off + 24]) != want:
                    data[cmd_off + 8:cmd_off + 24] = want
                    changed = True
                found = True
            cmd_off += size
        if not found:
            sys.exit(f"stable-uuid: {path}: slice at offset {off} has no LC_UUID")
    if changed:
        with open(path, "r+b") as f:
            f.write(data)
    print(f"stable-uuid: {path}: {'set' if changed else 'already set'}")


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    name = sys.argv[1]
    for path in sys.argv[2:]:
        if os.path.isfile(path):
            stabilize(path, name)
        else:
            print(f"stable-uuid: {path}: not there, skipped")


if __name__ == "__main__":
    main()
