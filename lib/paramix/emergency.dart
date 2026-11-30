// The quick way into the flash app, put into a ROM before it is written to the toy: B and C
// held while the toy starts (its reset button, or the keys that wake it) bring up the flash app
// instead of the game. tool/emergency explains how; this is hook.py in Dart.

import 'dart:typed_data';

import 'bytes.dart';

const int _code = 0x1000, _size = 0x10000;

/// [rom] with the hook, or null when it cannot take it. [plain] is the ROM's first program in
/// clear (64 KB: what the chip's loader puts into the program RAM), [hook] the bytes of
/// tool/emergency/hook.bin.
Uint8List? withEmergency(Uint8List rom, Uint8List plain, Uint8List hook, {bool toggle = false}) {
  if (rom.length != 0x1000000 || plain.length != _size || String.fromCharCodes(rom, 0, 8) != 'SONIXDEV') return null;
  if (u32(rom, 0x10) != 0x60000000 + _code || u32(rom, 0x14) != _size) return null;
  // the load table's sum is over the program in clear: it tells that [plain] is this ROM's
  if (crc32(plain) != u32(rom, 0x24)) return null;
  var end = _size;
  while (end > 0 && (plain[end - 1] == 0 || plain[end - 1] == 0xFF)) {
    end--;
  }
  final at = (end + 0x40 + 15) & ~15;
  if (at + hook.length > _size - 0x100) return null;
  for (var i = at; i < at + hook.length; i++) {
    if (plain[i] != 0 && plain[i] != 0xFF) return null;
  }
  final code = Uint8List.fromList(plain);
  final start = u32(code, 4);
  code.setAll(at, hook);
  w32(code, at + hook.length - 4, start); // the program's own start, where the hook goes on
  // a ROM still being tried out: every second start in a row (one press of reset) is the flash app
  w32(code, at + hook.length - 8, toggle ? 1 : 0);
  w32(code, 4, at | 1);
  final out = Uint8List.fromList(rom);
  out.setAll(_code, code);
  w32(out, 8, u32(out, 8) & ~1); // kept in clear; the sum stays on
  out.fillRange(0x80, 0x84, 0);
  w32(out, 0x24, crc32(code));
  return out;
}

/// The mark of a ROM of another board made over for the Paradise toy (tool/mylab_on_paradise.py):
/// not a Paradise edition, but meant for it. Still a try-out: it is only written with the hook's
/// reset toggle, so a dark screen is one press of reset away from the flash app.
bool madeForTheToy(Uint8List rom) {
  const mark = 'TAMA: MY LAB FOR THE PARADISE BOARD';
  return rom.length > 0x195200 && String.fromCharCodes(rom, 0x195110, 0x195110 + mark.length) == mark;
}

/// My Lab made over for the Paradise toy by ParaLab (x43x61x69.github.io/ParaLab, "Experimental,
/// Porting"): that port has run on real toys. It brings its own start, menu, flash tool and way
/// back (hold C and press reset), so it is written exactly as it is: no hook, no other rescue.
bool paraLabPort(Uint8List rom) {
  if (rom.length != 0x1000000 || String.fromCharCodes(rom, 0, 8) != 'SONIXDEV') return false;
  final tag = String.fromCharCodes(rom, 0x19D100, 0x19D108);
  return (tag == 'PLMLABP1' || tag == 'PXMLABP1') && String.fromCharCodes(rom, 0xFFE000, 0xFFE008) == 'SONIXDEV';
}

/// Whether [rom] already has the hook (its first program is in clear and starts behind itself).
bool hasEmergency(Uint8List rom, Uint8List hook) {
  if (rom.length < _code + _size || u32(rom, 8) & 1 != 0) return false;
  final at = (u32(rom, _code + 4) & ~1);
  if (at + hook.length > _size) return false;
  for (var i = 0; i < hook.length - 8; i++) {
    if (rom[_code + at + i] != hook[i]) return false;
  }
  return true;
}
