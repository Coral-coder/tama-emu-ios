# The app's flash app

`flashapp.bin` is Paramix Studio's flash app (third_party/paramix-studio/flash, GPL-3.0-or-later)
with `tama.patch` and a screen of its own (`make_assets.py`, `screen.png`):

- command 16 answers and then restarts the toy into its own firmware, so the app can leave the
  flash screen by itself;
- command 17 leaves the way the game itself goes to sleep, with a wake-up two seconds on: the
  game then comes back as from its sleep, without "continue" and without a date to set (in the
  emulator Neon Planets comes straight back to its planet);
- command 18 changes the speed of the toy's line after its answer (the app asks for 2 Mbaud
  when the adapter can follow); after three frames in a row that do not check out the flash app
  goes back to 460800 by itself;
- command 19 answers with the sums of up to 512 sectors at once, and all sums are worked out
  by a table: comparing the toy with a ROM is 16 questions instead of some 4000;
- command 20 takes a whole sector in one frame and writes it without the two blind waits of
  about a fifth of a second each that the Studio's writer has: it waits what an erase takes and
  looks whether the sector reads empty, then whether it reads as sent, and falls back to the
  Studio's writer when that did not hold. A sector that already holds the bytes is left alone;
- A or the dial's button held for about two seconds does the same on the toy, without the
  reset button under the case (not while a write is under way, and only once the key has been
  seen released);
- the screen shows the app's icon and English texts.

The restart first asks the core for a reset (AIRCR SYSRESETREQ); where that does nothing it
switches the watchdog on and stops feeding it. `tool/sync_paramix.sh` puts this build into the app.

Build (clang, ld.lld, llvm-objcopy, Python with Pillow; the unpatched source gives the Studio's
file byte for byte):

    sh tool/flashapp/build.sh

## Leaving the flash app: back to the game

A reset asked of the core (AIRCR, SYSRESETREQ) keeps the program RAM and starts what is in it.
With the flash app in there, that is the flash app again: the "restart" (command 16), the
key-hold exit and the fallback of the sleep exit all came back to the flash screen on a real toy.

Now the app puts the game's first program back first, as the chip's loader does at power-on:
the 64 KB the load table at flash 0 names, decrypted in software when the table says they are
encrypted (AES-256 over reversed blocks, the chain anew every 4 KB, device key 5AAF34FB),
checked against the table's CRC-32, then copied over the program RAM from the work RAM and the
reset asked. When the sum does not match, nothing of this is done and the older ways follow.

Checked: the decryption against four dumps on the host (sum matches each table); in the emulator
commands 16 and 17 sent to the app end in the running game. Not yet on a real toy.
