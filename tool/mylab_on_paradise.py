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
"""
import sys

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
TABLE = 0x198F14  # the keys' pins as a table in the flash: A, B, C

# The second program (the part the boot loader decrypts into the program RAM) holds the handler
# of the frame signal's interrupt: it tests and clears bit 12 of port 1's interrupt flags. That
# part is encrypted in counter mode, so a byte is changed by flipping the same bits in the
# flash: (address in the program RAM, bytes there, bytes wanted).
STAGE2 = 0x101000
RAM_SITES = [
    (0x2540, bytes.fromhex('000b'), bytes.fromhex('800a')),          # lsrs r0, r0, #12 -> #10
    (0x2560, bytes.fromhex('4ff48050'), bytes.fromhex('4ff48060')),  # mov.w r0, #0x1000 -> #0x400
]

def main():
    src, out = sys.argv[1:3]
    d = bytearray(open(src, 'rb').read())
    if d[0x100000:0x100007] != b'SN_FWIN':
        sys.exit('this is not a My Lab dump')
    for at, (old, new) in SITES.items():
        o = at + BASE
        if d[o] != old or d[o + 1] != 0x20:
            sys.exit('another version of the firmware: nothing changed (%08X)' % at)
    if bytes(d[TABLE:TABLE + 3]) != bytes([A[0], B[0], C[0]]):
        sys.exit('another version of the firmware: nothing changed (key table)')
    for at, (old, new) in SITES.items():
        d[at + BASE] = new
    d[TABLE:TABLE + 3] = bytes([A[1], B[1], C[1]])
    for at, old, new in RAM_SITES:
        for i, (x, y) in enumerate(zip(old, new)):
            d[STAGE2 + at + i] ^= x ^ y
    open(out, 'wb').write(d)
    print('%d places changed' % (len(SITES) + 1 + len(RAM_SITES)))

main()
