#!/bin/sh
# Builds the nanny's code (needs arm-none-eabi-gcc). No IT blocks: the app's emulator sets flags
# inside them, which the toy does not.
set -e
cd "$(dirname "$0")"
arm-none-eabi-gcc -mcpu=cortex-m4 -mthumb -Os -fno-if-conversion -fno-if-conversion2 -ffreestanding -nostdlib -Wall -T mod.ld hook.S tick.c -o mod.elf
arm-none-eabi-objcopy -O binary mod.elf mod.bin
rm mod.elf
ls -l mod.bin
