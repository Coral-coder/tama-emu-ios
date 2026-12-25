#!/usr/bin/env python3
"""Puts the nanny into a Tropical ROM of your own: patch.py in.bin mod.bin out.bin
Tried in the emulator only, on Tropical; not on a toy. Keep the unpatched ROM."""
import struct, sys

def bw(src, dst):
    """A Thumb B.W from src to dst."""
    off = dst - (src + 4)
    s = (off >> 24) & 1; i1 = (off >> 23) & 1; i2 = (off >> 22) & 1
    j1 = ((~(i1 ^ s)) & 1); j2 = ((~(i2 ^ s)) & 1)
    h1 = 0xF000 | (s << 10) | ((off >> 12) & 0x3FF)
    h2 = 0x9000 | (j1 << 13) | (j2 << 11) | ((off >> 1) & 0x7FF)
    return struct.pack('<HH', h1, h2)
def bl(src, dst):
    h1, h2 = struct.unpack('<HH', bw(src, dst))
    return struct.pack('<HH', h1, h2 | 0x4000)


def bl(src, dst):
    h1, h2 = struct.unpack('<HH', bw(src, dst))
    return struct.pack('<HH', h1, h2 | 0x4000)


def flash_off(a):
    return a - 0x10000000 + 0x11000


def patches(rom, code):
    """(flash offset, bytes) for each change; stops if the ROM is not the one this was made for."""
    at = flash_off(0x100C0000)
    assert rom[at:at + len(code)] == b'\xff' * len(code), 'no free room: not the expected ROM'
    out = [(at, code)]
    for site in (0x1001309c, 0x100130de):  # each step of the game's time processing
        assert rom[flash_off(site):flash_off(site) + 4] == bl(site, 0x100134bc), hex(site)
        out.append((flash_off(site), bl(site, 0x100C0000)))
    # the update handlers of the home screens, in the scene table (28 bytes a row)
    for row, orig, mine in ((28, 0x1001B301, 0x100C0021), (29, 0x1001B689, 0x100C0041), (30, 0x1001AAD9, 0x100C0061),
                            (31, 0x1001AAD9, 0x100C0061), (32, 0x10019F5D, 0x100C0081), (33, 0x1001A401, 0x100C00A1)):
        o = 0xA5830 + 28 * row + 8
        assert struct.unpack('<I', rom[o:o + 4])[0] == orig, row
        out.append((o, struct.pack('<I', mine)))
    return out


if __name__ == '__main__':
    src, mod, dst = sys.argv[1:4]
    rom, code = bytearray(open(src, 'rb').read()), open(mod, 'rb').read()
    for off, b in patches(bytes(rom), code):
        rom[off:off + len(b)] = b
    open(dst, 'wb').write(rom)
