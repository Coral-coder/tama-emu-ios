#!/bin/sh
# Compiles check.c for the console's processor and writes it into ../ui/CheckProgram.swift.
# Needs an LLVM with ld.lld and llvm-objcopy (LLVM=/path/to/bin).
set -e
cd "$(dirname "$0")"
L="${LLVM:+$LLVM/}"
T=$(mktemp -d)
printf 'SECTIONS { . = 0; .text : { KEEP(*(.vectors)) *(.text*) *(.rodata*) } /DISCARD/ : { *(.ARM.*) *(.comment) } }\n' > "$T/l.ld"
"${L}clang" --target=thumbv7em-none-eabi -mcpu=cortex-m4 -mfloat-abi=soft -Os -ffreestanding -fno-builtin -nostdlib -c check.c -o "$T/c.o"
"${L}ld.lld" -T "$T/l.ld" -e start "$T/c.o" -o "$T/c.elf"
"${L}llvm-objcopy" -O binary "$T/c.elf" "$T/c.bin"
cp "$T/c.bin" "${1:-/dev/null}"
{
  echo "import Foundation"
  echo
  echo "/// Compiled from program/check.c by program/build.sh: our own test program, no ROM."
  echo "let checkProgram = Data(base64Encoded: \"$(base64 < "$T/c.bin" | tr -d '\n')\")!"
} > ../ui/CheckProgram.swift
wc -c "$T/c.bin"
rm -rf "$T"
