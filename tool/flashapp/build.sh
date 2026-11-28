#!/bin/sh
# Builds the app's flash app: Paramix Studio's (third_party/paramix-studio/flash) with
# tama.patch and the app's own screen. Needs clang, ld.lld, llvm-objcopy and Python with Pillow.
set -e
cd "$(dirname "$0")/../.."
T="$(mktemp -d)"
cp -r third_party/paramix-studio/flash/src "$T/src"
patch -s -p0 "$T/src/fw.c" < tool/flashapp/tama.patch
python3 tool/flashapp/make_assets.py third_party/paramix-studio/flash/src/assets.h assets/icon/icon-transparent-1024.png "$T/src/assets.h"
sh "$T/src/build.sh" >/dev/null
cp "$T/flashapp.bin" tool/flashapp/flashapp.bin
cp "$T/src/assets.h.png" tool/flashapp/screen.png
rm -rf "$T"
ls -l tool/flashapp/flashapp.bin
