# The quick way into the flash app: B and C

`hook.py <ROM> <out>` gives a ROM a way back that does not depend on its game starting:
**hold B and C while the toy starts** (press reset with both down, or wake the sleeping toy
with both and keep them down a moment) and it comes up in the flash app (the app's own, `tool/flashapp`)
and can be written again.

How: the chip's loader copies the ROM's first program (64 KB at 0x1000) into the program RAM
and starts it at its reset vector. `hook.S` (144 bytes) is put behind that program and the
vector points at it. It watches the keys for a moment: B and C down all that time and A up starts the flash app of the rescue
area (0xFF0000); anything else goes on to the program's own start. The program is kept in clear
with the load table's check sum set anew (the sum is the CRC-32 of the program in clear, also
on the encrypted originals), and the rescue area is written as Paramix Studio does it.

In the emulator (`examples/bootkey.rs`): Neon Planets and the My Lab patched for the Paradise
start as before without a key, with one key, with a short press of both or with A held too,
and are in the flash app with B and C held (`examples/wakekeys.rs`: the same when a sleeping
toy is woken with them). The app puts the hook in when it writes a ROM (Quick switch).

Not tried on a real toy. Open there: whether the keys read at all this early (the hook takes
"nothing reads high" as the normal start, so the worst case is that the key does nothing).

## How the flash app is started (and how it must not be)

The hook copies the 64 KB of the rescue area into the program RAM and then asks the core for a
reset (AIRCR, SYSRESETREQ), exactly as Paramix's own start stub does for every program it starts
(third_party/paramix-studio/feld/src/stub/stub.S, `realstart`). On the chip that reset puts all
peripherals back as after power-on, keeps the program RAM and starts what is in it.

The first version jumped straight into the copied app. On a real toy the flash screen came up
but the serial line stayed dead: no tool could connect. The emulator did not show it, because
it did not model the reset (it does now: native/tama_core/src/lib.rs, `reset_doux`).

The same property means a flash app that asks for this reset (its command 16, and the fallback
after its sleep exit) starts itself again on a real toy rather than the game.
