#!/usr/bin/env python3
"""Adds the emergency way into the flash app to a ROM: hold B and C and press reset
(or wake the sleeping toy with both held).

    hook.py [--toggle] <ROM in> <ROM out> [flash app]

--toggle is for a ROM that is still being tried out: every second start in a row without the
power going (press reset once) is the flash app, whatever the keys do.

The chip's loader copies the first program (64 KB at 0x1000) into the program RAM. Here that
program gets a few instructions behind its end and its reset vector points at them (hook.S):
with B and C held at a start they start the flash app of the rescue area instead. The program is then
kept in the flash in clear (the loader takes that: the rescue start is in clear too) with the
check sum of the load table set anew. The rescue area (flash app at 0xFF0000, its table at
0xFFE000) is written as Paramix Studio does it, when it is not there yet.

Not tried on a real toy. Needs clang, ld.lld, llvm-objcopy and the Python package cryptography.
"""
import os, struct, subprocess, sys, tempfile, zlib
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

HERE = os.path.dirname(os.path.abspath(__file__))
CODE, SIZE = 0x1000, 0x10000
RESCUE, RESCUE_TAB, RESCUE_CODE = 0xFF0000, 0xFFE000, 0xE000
KEY = 0x5AAF34FB  # the device key every Paradise dump opens with

def ecb(key, decrypt=False):
    c = Cipher(algorithms.AES(key), modes.ECB())
    return c.decryptor() if decrypt else c.encryptor()

def decrypt_code(d, device_key):
    """The first program in clear (Capybara's sonix.rs: AES-256 CBC over reversed blocks, the IV anew every 4 KB)."""
    key = bytes(d[0x28:0x48])[::-1]
    iv = bytearray(key[16:32])
    for i, b in enumerate(device_key.to_bytes(4, 'big') * 4):
        iv[i] ^= b
    iv = ecb(key[:16]).update(bytes(iv))
    dec = ecb(key, True)
    out = bytearray()
    for s in range(0, SIZE, 0x1000):
        prev = iv
        for b in range(s, s + 0x1000, 16):
            ct = bytes(d[CODE + b:CODE + b + 16])[::-1]
            pt = bytes(x ^ y for x, y in zip(dec.update(ct), prev))
            prev = ct
            out += pt[::-1]
    return out

def build_hook(at, original, toggle=False):
    with tempfile.TemporaryDirectory() as t:
        o, e, b = (os.path.join(t, n) for n in ('h.o', 'h.elf', 'h.bin'))
        subprocess.run(['clang', '--target=thumbv7em-none-eabi', '-mcpu=cortex-m4', '-c', os.path.join(HERE, 'hook.S'), '-o', o], check=True)
        ld = os.path.join(t, 'h.ld')
        open(ld, 'w').write('ENTRY(hook)\nSECTIONS { . = 0x%X; .text : { *(.text*) } /DISCARD/ : { *(.ARM.*) *(.comment) } }\n' % at)
        subprocess.run(['ld.lld', '-T', ld, '--no-rosegment', o, '-o', e], check=True)
        subprocess.run(['llvm-objcopy', '-O', 'binary', '-j', '.text', e, b], check=True)
        code = bytearray(open(b, 'rb').read())
    code[-8:] = struct.pack('<II', 1 if toggle else 0, original)
    return bytes(code)

def main():
    args = [a for a in sys.argv[1:] if a != '--toggle']
    toggle = '--toggle' in sys.argv
    src, out = args[:2]
    app = open(args[2] if len(args) > 2 else os.path.join(HERE, '..', 'flashapp', 'flashapp.bin'), 'rb').read()
    d = bytearray(open(src, 'rb').read())
    if d[:8] != b'SONIXDEV' or len(d) != 0x1000000:
        sys.exit('not a 16 MB dump of this chip')
    cfg, addr, size = struct.unpack_from('<I', d, 8)[0], struct.unpack_from('<I', d, 0x10)[0], struct.unpack_from('<I', d, 0x14)[0]
    if addr != 0x60000000 + CODE or size != SIZE:
        sys.exit('the first program is not where it is expected')
    code = decrypt_code(d, KEY) if cfg & 1 else bytearray(d[CODE:CODE + SIZE])
    if zlib.crc32(bytes(code)) != struct.unpack_from('<I', d, 0x24)[0]:
        sys.exit('the first program does not check out (another device key?)')
    sp, pc = struct.unpack_from('<II', code, 0)
    end = len(code)
    while end > 0 and code[end - 1] in (0, 0xFF):
        end -= 1
    at = (end + 0x40 + 15) & ~15
    hook = build_hook(at, pc, toggle)
    # the same bytes work at any address (a multiple of 4): kept for the app
    blob = bytearray(hook)
    blob[-8:] = bytes(8)
    open(os.path.join(HERE, 'hook.bin'), 'wb').write(blob)
    if at + len(hook) > SIZE - 0x100:
        sys.exit('no room behind the first program')
    if any(b not in (0, 0xFF) for b in code[at:at + len(hook)]):
        sys.exit('the room behind the first program is in use')
    code[at:at + len(hook)] = hook
    struct.pack_into('<I', code, 4, at | 1)
    d[CODE:CODE + SIZE] = code
    struct.pack_into('<I', d, 8, cfg & ~1)          # in clear (the check sum stays on)
    d[0x80:0x84] = bytes(4)                         # encrypter mark off
    struct.pack_into('<I', d, 0x24, zlib.crc32(bytes(code)))
    # the rescue area, as Paramix Studio's rescueBlock lays it out
    if d[RESCUE_TAB:RESCUE_TAB + 8] != b'SONIXDEV':
        if d[RESCUE:RESCUE + 0x10000] != b'\xff' * 0x10000:
            sys.exit('0xFF0000 is in use: no room for the flash app')
        if len(app) > RESCUE_CODE:
            sys.exit('the flash app is too large for the rescue area')
        block = bytearray(b'\xff' * 0x10000)
        block[:len(app)] = app
        tab = bytearray(d[:0x1000])
        struct.pack_into('<I', tab, 8, cfg & ~1)
        struct.pack_into('<I', tab, 0x10, 0x60000000 + RESCUE)
        struct.pack_into('<I', tab, 0x14, RESCUE_CODE)
        struct.pack_into('<I', tab, 0x24, zlib.crc32(bytes(block[:RESCUE_CODE])))
        tab[0x80:0x84] = bytes(4)
        block[RESCUE_TAB - RESCUE:RESCUE_TAB - RESCUE + 0x1000] = tab
        d[RESCUE:RESCUE + 0x10000] = block
    open(out, 'wb').write(d)
    print('hook at 0x%X (%d bytes), the program starts at 0x%X' % (at, len(hook), pc & ~1))

main()
