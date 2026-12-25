#!/bin/sh
# Builds what the app puts into a ROM for the nanny (needs arm-none-eabi-gcc, clang, lld, llvm):
#   nanny_tropical.bin  the nanny itself (hook.S, tick.c)
#   feld_nanny.bin      Paramix Studio's menu with the Nanny page (menu.patch)
# Both are committed; tool/sync_paramix.sh puts them beside the other programs.
# No IT blocks: the app's emulator sets flags inside them, which the toy does not.
set -e
cd "$(dirname "$0")"
top=$(cd ../.. && pwd)
tmp=$(mktemp -d)
arm-none-eabi-gcc -mcpu=cortex-m4 -mthumb -Os -fno-if-conversion -fno-if-conversion2 -ffreestanding -nostdlib -Wall -T mod.ld hook.S tick.c -o "$tmp/mod.elf"
arm-none-eabi-objcopy -O binary "$tmp/mod.elf" "$PWD/nanny_tropical.bin"
cp -r "$top/third_party/paramix-studio" "$tmp/studio"
patch -d "$tmp/studio" -p1 --quiet < menu.patch
sh "$tmp/studio/feld/src/feld/build.sh" >/dev/null
cp "$tmp/studio/feld/src/feld/feld.bin" "$PWD/feld_nanny.bin"
rm -rf "$tmp"
chmod 644 nanny_tropical.bin feld_nanny.bin
ls -l nanny_tropical.bin feld_nanny.bin
