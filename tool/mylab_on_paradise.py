#!/usr/bin/env python3
"""Retargets a My Lab dump to the Paradise's board, as far as that is known.

    mylab_on_paradise.py <My Lab dump> <out>

My Lab and the Paradise share the chip, but not the board:

                      My Lab             Paradise
    frame signal      P1.12              P1.10   (also in its interrupt handler)
    key A / + / next  P1.15              P0.9
    key B / OK        P1.14              P0.11
    key C / back      P1.13              P0.10
    panel             128 x 160, lying   128 x 128, upright

This changes the pin numbers the program hands to the chip's pin functions (every place is
checked to hold the expected instruction first; a dump of another version is refused). It does
NOT change the panel: its control lines, its start-up commands and the picture's size and
direction are as on My Lab. The emulator cannot tell whether a real Paradise panel would show
anything with them. Nothing here has run on a real toy.

Since the first version this also retargets the panel, still without a real toy to try it on:
  - the panel's start-up value for the picture's direction (MADCTL) becomes 0x68: axes swapped,
    one mirrored, the Paradise's colour order, so the picture My Lab draws lying on its side
    stands upright on the Paradise's panel;
  - the window is the Paradise's 128 x 128 with its offsets, and of each frame of 160 lines the
    middle 128 are sent: 16 columns are lost at the left and at the right of every screen;
  - before every transfer to the panel the Paradise's panel lines are put in order (mylab_pins.S);
  - the boot loader in front of the main program reads the Paradise's keys too, so it cannot
    take a floating pin for a held key and stop in its own menu.
"""
import os, struct, subprocess, sys, tempfile

BASE = 0x111000 - 0x10000000  # the program's window: address 0x10000000 is flash 0x111000
TE, A, B, C = (0x1C, 0x1A), (0x1F, 0x09), (0x1E, 0x0B), (0x1D, 0x0A)
# `movs r0, #pin` in front of a call of a pin function
SITES = {
    0x10044DB4: TE, 0x10055C60: TE, 0x10053798: TE, 0x100537C4: TE, 0x100537D2: TE,
    0x1003F6BA: TE,  # its interrupt is switched on here
    0x1001C426: C, 0x1001C43A: B, 0x1001C446: A,
    0x10044DBE: C, 0x10044DCA: B, 0x10044DD6: A,
    0x10055C6A: C, 0x10055C76: B, 0x10055C82: A,
    0x10067D6E: C, 0x10067D7E: B, 0x10067D8E: A,
    0x10067DB4: C, 0x10067DC0: B, 0x10067DC8: A,
}
# The keys' pins are also read out of a small table in the work RAM (A, B, C), which the
# program fills at start from data this tool does not reach. The places that take the table's
# address (movw r0 / movt r0) get the address of a table of our own in the flash instead.
TABLE_USERS = {'main': (0x100054C8, 0x10005884), 'boot': (0x1000618C, 0x10006278)}
TABLE_WAS = {'main': bytes.fromhex('40f29420c1f60000'), 'boot': bytes.fromhex('40f21400c1f60000')}

# The boot loader (its window: address 0x10000000 is flash 0x11000) has the same kind of places.
BOOT_BASE = 0x11000 - 0x10000000
BOOT_SITES = {
    0x1000F5EE: TE, 0x10011042: TE, 0x10015CD0: TE, 0x10015CFC: TE, 0x10015D0A: TE, 0x100164BC: TE,
    0x1001104C: C, 0x100164C6: C, 0x10019BBE: C, 0x10019C04: C,
    0x10011058: B, 0x100164D2: B, 0x10019BCE: B, 0x10019C10: B,
    0x10011064: A, 0x100164DE: A, 0x10019BDE: A, 0x10019C18: A,
}

# The panel. (address, bytes there, bytes wanted), in the main program's window.
PANEL = [
    # the window set at start: (0, 0)-(127, 159) -> columns 1..128, rows 2..129 (the Paradise's
    # offsets, the other way round because the axes are swapped)
    (0x10016922, bytes.fromhex('002000217f229f23'), bytes.fromhex('0120022180228123')),
    # a frame: 128 x 128 pixels from line 16 of the buffer on, instead of 128 x 160 from its start
    #   add.w r0, r0, #0x1000 ; str r0, [sp] ; movs r0, #1 ; movs r1, #2 ; movs r2, #0x80 ; movs r3, #0x81
    (0x100537A8, bytes.fromhex('8446002000217f229f23cdf800c0'), bytes.fromhex('00f58050009001200221802281 23'.replace(' ', ''))),
    # the picture's direction at start: the value sent after command 0x36, movs r0, #0 -> #0x68
    # (MV | MX | BGR: axes swapped, one mirrored, the Paradise's colour order)
    (0x1001252E, bytes.fromhex('0020'), bytes.fromhex('6820')),
]
# the two jumps to the panel's send functions, and the room the new code goes into
JUMPS = (0x10068B4C, 0x10068B60)
ROOM = 0x195000
MARK = b'TAMA: MY LAB FOR THE PARADISE BOARD'

# The second program (the part the boot loader decrypts into the program RAM) holds the handler
# of the frame signal's interrupt: it tests and clears bit 12 of port 1's interrupt flags. That
# part is encrypted in counter mode, so a byte is changed by flipping the same bits in the
# flash: (address in the program RAM, bytes there, bytes wanted).
STAGE2 = 0x101000
RAM_SITES = [
    (0x2540, bytes.fromhex('000b'), bytes.fromhex('800a')),          # lsrs r0, r0, #12 -> #10
    (0x2560, bytes.fromhex('4ff48050'), bytes.fromhex('4ff48060')),  # mov.w r0, #0x1000 -> #0x400
]

def movw_movt_bx(addr, reg=12):
    """movw r, #lo ; movt r, #hi ; bx r12 : the form of the jumps in the flash."""
    def mov(op, imm16):
        imm4, i, imm3, imm8 = imm16 >> 12, (imm16 >> 11) & 1, (imm16 >> 8) & 7, imm16 & 0xFF
        return struct.pack('<HH', op | i << 10 | imm4, imm3 << 12 | reg << 8 | imm8)
    return mov(0xF240, addr & 0xFFFF) + mov(0xF2C0, addr >> 16) + bytes.fromhex('6047')

def jump_target(code):
    """Where a movw/movt r12 pair points."""
    def imm(w1, w2):
        return (w1 & 0xF) << 12 | ((w1 >> 10) & 1) << 11 | ((w2 >> 12) & 7) << 8 | (w2 & 0xFF)
    a, b, c, d = struct.unpack_from('<HHHH', code, 0)
    if a & 0xFBF0 != 0xF240 or c & 0xFBF0 != 0xF2C0 or code[8:10] != bytes.fromhex('6047'):
        return None
    return imm(a, b) | imm(c, d) << 16

def build_pins(at, to_a, to_b):
    here = os.path.dirname(os.path.abspath(__file__))
    with tempfile.TemporaryDirectory() as t:
        o, e, b, ld = (os.path.join(t, n) for n in ('p.o', 'p.elf', 'p.bin', 'p.ld'))
        subprocess.run(['clang', '--target=thumbv7em-none-eabi', '-mcpu=cortex-m4', '-c', os.path.join(here, 'mylab_pins.S'), '-o', o], check=True)
        open(ld, 'w').write('SECTIONS { . = 0x%X; .text : { *(.text*) } /DISCARD/ : { *(.ARM.*) *(.comment) } }\n' % at)
        subprocess.run(['ld.lld', '-T', ld, '--no-rosegment', '-e', 'pins_a', o, '-o', e], check=True)
        subprocess.run(['llvm-objcopy', '-O', 'binary', '-j', '.text', e, b], check=True)
        sym = subprocess.run(['llvm-nm', e], check=True, capture_output=True, text=True).stdout
        code = bytearray(open(b, 'rb').read())
    code[-8:] = struct.pack('<II', to_a, to_b)
    addr = {l.split()[2]: int(l.split()[0], 16) for l in sym.splitlines() if len(l.split()) == 3}
    return bytes(code), addr['pins_a'] | 1, addr['pins_b'] | 1

def main():
    src, out = sys.argv[1:3]
    d = bytearray(open(src, 'rb').read())
    if d[0x100000:0x100007] != b'SN_FWIN':
        sys.exit('this is not a My Lab dump')
    for at, (old, new) in SITES.items():
        o = at + BASE
        if d[o] != old or d[o + 1] != 0x20:
            sys.exit('another version of the firmware: nothing changed (%08X)' % at)
    for part, base in (('main', BASE), ('boot', BOOT_BASE)):
        for at in TABLE_USERS[part]:
            if bytes(d[at + base:at + base + 8]) != TABLE_WAS[part]:
                sys.exit('another version of the firmware: nothing changed (key table %08X)' % at)
    for at, (old, new) in BOOT_SITES.items():
        o = at + BOOT_BASE
        if d[o] != old or d[o + 1] != 0x20:
            sys.exit('another version of the firmware: nothing changed (boot loader %08X)' % at)
    for at, old, new in PANEL:
        if bytes(d[at + BASE:at + BASE + len(old)]) != old:
            sys.exit('another version of the firmware: nothing changed (panel %08X)' % at)
    if any(b != 0xFF for b in d[ROOM:ROOM + 0x100]):
        sys.exit('another version of the firmware: nothing changed (panel table)')
    targets = [jump_target(d[j + BASE:j + BASE + 10]) for j in JUMPS]
    if None in targets:
        sys.exit('another version of the firmware: nothing changed (panel jumps)')
    for at, (old, new) in SITES.items():
        d[at + BASE] = new
    for at, (old, new) in BOOT_SITES.items():
        d[at + BOOT_BASE] = new
    for at, old, new in PANEL:
        d[at + BASE:at + BASE + len(new)] = new
    code, pa, pb = build_pins(ROOM - BASE, targets[0], targets[1])
    d[ROOM:ROOM + len(code)] = code
    for j, to in zip(JUMPS, (pa, pb)):
        d[j + BASE:j + BASE + 10] = movw_movt_bx(to)
    # our key table, read through the flash's plain address (the same from both programs)
    table = ROOM + 0x100
    d[table:table + 4] = bytes([A[1], B[1], C[1], 0])
    # a mark for the emulator: this dump sits on the Paradise's board
    d[table + 0x10:table + 0x10 + len(MARK)] = MARK
    for part, base in (('main', BASE), ('boot', BOOT_BASE)):
        for at in TABLE_USERS[part]:
            d[at + base:at + base + 8] = movw_movt_bx(0x60000000 + table, reg=0)[:8]
    for at, old, new in RAM_SITES:
        for i, (x, y) in enumerate(zip(old, new)):
            d[STAGE2 + at + i] ^= x ^ y
    open(out, 'wb').write(d)
    print('%d places changed' % (len(SITES) + 3 + len(RAM_SITES) + len(BOOT_SITES) + len(PANEL) + len(JUMPS)))

main()
