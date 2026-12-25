#!/bin/bash
# Plays the real games for a while and prints numbers about them, never anything of what is in
# them (the logs are public): src/main.rs. Needs the games in assets/roms
# (tool/roms.sh decrypt) or takes dumps:
#   tool/real_games/run.sh [seconds left alone] [game or dump...]
set -euo pipefail
cd "$(dirname "$0")/../.."
alone="${1:-300}"
[ $# -gt 0 ] && shift
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
(cd tool/real_games && cargo build --release --quiet 2> /dev/null)
[ $# -gt 0 ] || set -- $(ls assets/roms 2> /dev/null | sed -n 's/^\(paradise-.*\)\.bin\.gz$/\1/p')
dumps=()
for g in "$@"; do
  if [ -f "$g" ]; then
    dumps+=("$g")
  elif [ -f "assets/roms/$g.bin.gz" ]; then
    gunzip -c "assets/roms/$g.bin.gz" > "$work/$g.bin"
    dumps+=("$work/$g.bin")
  fi
done
if [ ${#dumps[@]} -eq 0 ]; then echo "no games here (no ROM_KEY): nothing to play"; exit 0; fi
# one after the other: the speed is measured
for d in "${dumps[@]}"; do
  id=$(basename "$d" .bin)
  key=$(python3 -c "
import json, os, sys
f = 'assets/roms/index.json'
e = [e for e in (json.load(open(f)) if os.path.exists(f) else []) if e['id'] == sys.argv[1]]
print((e[0].get('key') if e else None) or '5AAF34FB')" "$id")
  echo "== $id"
  if [ "$alone" = awake ]; then
    case $id in
      *water|*land|*sky) w="18001BFE:2 18001BF4:2 18005F94:4 1801EDF7:1 1801EDF5:1" ;;
      *jade*) w="18001BFE:2 18001BF4:2 18005F54:4 1801EDFF:1 1801EDFD:1" ;;
      *) w="18001CBE:2 18001CB4:2 18006018:4 1801EED7:1 1801EED5:1" ;;
    esac
    tool/real_games/target/release/awake "$d" "$key" "$work" $w; continue
  fi
  tool/real_games/target/release/real_games "$d" "$key" "$work/save" "$alone"
  # how much a save weighs, packed as it is and packed against its ROM
  [ -s "$work/save" ] && python3 - "$d" "$work/save" <<'PY'
import struct, sys, zlib, lzma
rom, s = open(sys.argv[1], 'rb').read(), open(sys.argv[2], 'rb').read()
i = 36 + struct.unpack_from('<I', s, 32)[0] * 8
n = struct.unpack_from('<I', s, i)[0]
i += 4
diff = b''
for _ in range(n):
    p, l = struct.unpack_from('<II', s, i)
    i += 8
    page, old = s[i:i + l], rom[p * 4096:p * 4096 + l].ljust(l, b'\xff')
    diff += bytes(a ^ b for a, b in zip(page, old))
    i += l
print(f'save: {n} pages, {len(s)} bytes, packed {len(zlib.compress(s, 9))} / {len(lzma.compress(s))}, against the ROM {len(zlib.compress(diff, 9))} / {len(lzma.compress(diff))}')
PY
  rm -f "$work/save"
done
