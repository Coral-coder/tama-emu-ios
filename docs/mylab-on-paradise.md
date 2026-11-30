# My Lab on the Paradise's board

Where this stands. Nothing here has run on a real toy, and it is not what to put on one.

**For a real toy, use ParaLab's port** (https://x43x61x69.github.io/ParaLab/, "Experimental,
Porting"; source github.com/x43x61x69/ParaLab, `src/mylab_menu.js`, `installParadiseGame`). It
has run on Paradise hardware. Its source shows what this try lacks: the display's SPI must move
to the other pin group (the default one owns the A and B keys on the Paradise), the pad
registers of P0 and P1 are written again after the display's start and need the Paradise's
values there too, P2.3 must stay an input, its own frame presenter and sleep path, and the
wheel mapped onto My Lab's menus. The app writes a ParaLab port as it is (`paraLabPort` in
lib/paramix/emergency.dart) and no longer writes this try to a toy.

## What differs

Both are the same chip with the same device key. The My Lab firmware is two programs (a boot
loader that decrypts the main one into the program RAM with the chip's AES engine, counter
mode), the Paradise's is one. On the board:

|                    | My Lab                  | Paradise              |
| ------------------ | ----------------------- | --------------------- |
| frame signal (TE)  | P1.12                   | P1.10                 |
| key A / + / next   | P1.15                   | P0.9                  |
| key B / OK         | P1.14                   | P0.11                 |
| key C / back       | P1.13                   | P0.10                 |
| dial               | none                    | P0.8, P2.0, P2.1      |
| panel              | 128 x 160, lying        | 128 x 128, upright    |
| panel reset, D/C   | P0.4, P0.5              | P0.4, P0.5            |
| other outputs      | P0.8, P1.11, P2.3       | P1.5 (panel CS), P1.9 (panel power), P1.11 |

(Outputs: what each firmware switches to output in its first ten seconds, `examples/pins.rs`.)

## What works, in the emulator

`tool/mylab_on_paradise.py` changes the pin numbers the program hands to the chip's pin
functions (frame signal and keys, 21 places and the keys' table) and the frame signal's
interrupt handler, which sits in the encrypted part (counter mode: the same bits are flipped
in the flash). The boot loader takes the changed program: it checks no sum over it.

With the core told to be the Paradise's board (`tama_set_board(t, 1)`, `BOARD=paradise` for
`examples/probe.rs`: frame signal on P1.10, the keys on the Paradise's pins) the patched dump
boots, shows its title and menu and takes the three keys. Unpatched it stays dark there,
waiting for a frame signal on a pin where none comes.

## The two panels

Both speak the same command set (the ST7735 family); what each firmware sends at start
(`examples/panel.rs`):

|                  | My Lab                       | Paradise                         |
| ---------------- | ---------------------------- | -------------------------------- |
| MADCTL (0x36)    | 0x00                         | 0x08 (colours in the other order) |
| columns (0x2A)   | 0 to 127                     | 2 to 129                         |
| rows (0x2B)      | 0 to 159                     | 1 to 128                         |
| frame            | 128 x 160                    | 128 x 128                        |
| first command    | 0x01 (software reset)        | 0x11                             |

So for a picture the right way up on the Paradise: MADCTL with the axes swapped and the
Paradise's colour order, the window on the Paradise's 128 x 128 with its offsets, and of each
frame only 128 of the 160 lines sent. The lines My Lab drives low at start (P0.8, P2.3) take the
place of the Paradise's P1.5 and P1.9, which its own firmware drives low.

## A way back

`tool/emergency` puts "hold B and press reset: the flash app" into a ROM, also this one. In
the emulator the patched My Lab with it starts as before, and comes up in the flash app with B
held.

## Where it stands now

`tool/mylab_on_paradise.py` makes the whole change (49 places): the pins as above in the main
program and in the boot loader, the frame signal's interrupt, the keys' table, the panel's
direction (MADCTL 0x68), its window (the Paradise's 128 x 128 with its offsets, the axes
swapped), 128 of the 160 lines of every frame, and the Paradise's panel lines before every
transfer (`tool/mylab_pins.S`). The result is in the app as "My Lab for the toy".

Checked in the emulator, on the Paradise's board (`examples/glass.rs` follows what the firmware
tells the panel and lays the picture out as that controller would; with the Paradise's own
firmware it gives the Paradise's picture): the picture stands upright, 16 columns short at the
left and the right; A moves the menu's cursor, B confirms; the lab and its first game come up.

Not checked, because the emulator does not model it: whether the panel's lines and pin
functions are right on the real board (they are the Paradise firmware's own values for port 1),
the backlight, sound, the link port, sleep and waking.

So it is written to a toy only with the way back built in (`tool/emergency`, `--toggle`): one
press of reset and the toy is in the flash app, whatever the screen shows.

## Still open

- 32 columns of every screen are lost (My Lab draws 160 wide).
- Everything in "not checked" above.
