#!/bin/sh
# Builds what the app puts into a ROM for the nanny (needs arm-none-eabi-gcc, clang, lld, llvm):
#   assets/paramix/nanny_tropical.bin  the nanny itself (hook.S, tick.c)
#   assets/paramix/feld_nanny.bin      Paramix Studio's menu with the Nanny page (menu.patch)
# No IT blocks: the app's emulator sets flags inside them, which the toy does not.
set -e
cd "$(dirname "$0")"
top=$(cd ../.. && pwd)
tmp=$(mktemp -d)
arm-none-eabi-gcc -mcpu=cortex-m4 -mthumb -Os -fno-if-conversion -fno-if-conversion2 -ffreestanding -nostdlib -Wall -T mod.ld hook.S tick.c -o "$tmp/mod.elf"
arm-none-eabi-objcopy -O binary "$tmp/mod.elf" "$top/assets/paramix/nanny_tropical.bin"
cp -r "$top/third_party/paramix-studio" "$tmp/studio"
patch -d "$tmp/studio" -p1 --quiet < menu.patch
sh "$tmp/studio/feld/src/feld/build.sh" >/dev/null
cp "$tmp/studio/feld/src/feld/feld.bin" "$top/assets/paramix/feld_nanny.bin"
rm -rf "$tmp"
ls -l "$top/assets/paramix/nanny_tropical.bin" "$top/assets/paramix/feld_nanny.bin"
