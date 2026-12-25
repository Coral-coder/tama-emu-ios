#!/bin/sh
# Builds what the app puts into a ROM for the nanny (needs arm-none-eabi-gcc, clang, lld, llvm):
#   nanny_<game>.bin  the nanny itself (hook.S, tick.c), one per game (games.sh)
#   feld_nanny.bin    Paramix Studio's menu with the Nanny page (menu.patch)
# All are committed; tool/sync_paramix.sh puts them beside the other programs.
# No IT blocks: the app's emulator sets flags inside them, which the toy does not.
set -e
cd "$(dirname "$0")"
. ./games.sh
top=$(cd ../.. && pwd)
tmp=$(mktemp -d)
for g in $GAMES; do
  eval "defs=\$$g"
  # shellcheck disable=SC2086,SC2154
  arm-none-eabi-gcc -mcpu=cortex-m4 -mthumb -Os -fno-if-conversion -fno-if-conversion2 -ffreestanding -nostdlib -Wall \
    $defs -E -P -x assembler-with-cpp hook.S > "$tmp/hook_$g.s"
  addr=$(echo "$defs" | sed -E 's/.*-DMOD_AT=(0x[0-9A-F]+).*/\1/')
  sed "s/MOD_AT/$addr/" mod.ld > "$tmp/mod_$g.ld"
  # shellcheck disable=SC2086
  arm-none-eabi-gcc -mcpu=cortex-m4 -mthumb -Os -fno-if-conversion -fno-if-conversion2 -ffreestanding -nostdlib -Wall \
    $defs -T "$tmp/mod_$g.ld" "$tmp/hook_$g.s" tick.c -o "$tmp/$g.elf"
  arm-none-eabi-objcopy -O binary "$tmp/$g.elf" "$PWD/nanny_$g.bin"
done
cp -r "$top/third_party/paramix-studio" "$tmp/studio"
patch -d "$tmp/studio" -p1 --quiet < menu.patch
sh "$tmp/studio/feld/src/feld/build.sh" >/dev/null
cp "$tmp/studio/feld/src/feld/feld.bin" "$PWD/feld_nanny.bin"
rm -rf "$tmp"
chmod 644 nanny_*.bin feld_nanny.bin
ls -l nanny_*.bin feld_nanny.bin
