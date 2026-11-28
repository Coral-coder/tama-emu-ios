# My Lab on the Paradise's board

Where this stands. Nothing here has run on a real toy.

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

## What is not solved

- **The picture.** The program draws 160 x 128 into a buffer that lies on its side and sends
  all 160 lines. A panel of 128 lines shows the first 128, sideways: that is what the emulator
  shows in this mode. Upright needs the panel told to swap its axes (its MADCTL command) and
  the frame cut to 128 x 128, so 32 columns of every screen are lost. Not done.
- **The panel's lines.** The Paradise's panel wants P1.5 (chip select) and P1.9 (power) driven;
  My Lab never touches them and drives P0.8 and P2.3 instead. On the Paradise P0.8 is the
  dial's button. Which of My Lab's lines is which is not known yet, and the emulator does not
  model them: it shows a picture whatever these lines do. A real Paradise would stay dark
  until this is right.
- **The panel's start-up commands** are My Lab's panel's, not the Paradise's.
- Sound, the link port, sleep and wake-up on a key were not looked at.
