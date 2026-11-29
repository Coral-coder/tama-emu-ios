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
- A or the dial's button held for about two seconds does the same on the toy, without the
  reset button under the case (not while a write is under way, and only once the key has been
  seen released);
- the screen shows the app's icon and English texts.

The restart first asks the core for a reset (AIRCR SYSRESETREQ); where that does nothing it
switches the watchdog on and stops feeding it. `tool/sync_paramix.sh` puts this build into the app.

Build (clang, ld.lld, llvm-objcopy, Python with Pillow; the unpatched source gives the Studio's
file byte for byte):

    sh tool/flashapp/build.sh
