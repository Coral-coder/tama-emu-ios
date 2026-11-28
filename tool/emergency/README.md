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
