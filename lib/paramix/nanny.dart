// The nanny in the toy's ROM: a few hundred bytes of our own code (tool/nanny_mod) that run with
// the game's clock and hire the sitter, clean, feed and play as set on the toy's Nanny page.
// Tropical only so far.
import 'dart:typed_data';

import 'bytes.dart';
import 'edition.dart';

// The code sits in the unused end of the last page before the picture archive (flash 0x110A00): the
// menu and the field switch look for free pages below it, so it must not take one of those.
const int _code = 0x100FFA00, _room = 0x600, _scenes = 0xA5830, _row = 28;
// the two calls in the game's time processing that go through the nanny first
const List<int> _sites = [0x1001309c, 0x100130de];
const int _time = 0x100134bc;
// (scene table row, the game's update handler, the nanny's step in front of it)
const List<(int, int, int)> _screens = [
  (28, 0x1001B301, _code + 0x21),
  (29, 0x1001B689, _code + 0x41),
  (30, 0x1001AAD9, _code + 0x61),
  (31, 0x1001AAD9, _code + 0x61),
  (32, 0x10019F5D, _code + 0x81),
  (33, 0x1001A401, _code + 0xA1),
  (74, 0x10014DBD, _code + 0xC1), // the farewell after a death
];

/// Flash offset of an address in the running game.
int _off(int a) => a - 0x10000000 + 0x11000;

/// A Thumb BL from [src] to [dst].
Uint8List _bl(int src, int dst) {
  final d = dst - (src + 4);
  final s = (d >> 24) & 1, i1 = (d >> 23) & 1, i2 = (d >> 22) & 1;
  final j1 = (~(i1 ^ s)) & 1, j2 = (~(i2 ^ s)) & 1;
  final h1 = 0xF000 | (s << 10) | ((d >> 12) & 0x3FF);
  final h2 = 0xD000 | (j1 << 13) | (j2 << 11) | ((d >> 1) & 0x7FF);
  return Uint8List.fromList([h1 & 255, h1 >> 8, h2 & 255, h2 >> 8]);
}

bool _at(Uint8List rom, int off, List<int> b) {
  for (var i = 0; i < b.length; i++) {
    if (rom[off + i] != b[i]) return false;
  }
  return true;
}

/// The ROM already has the nanny.
bool nannyHas(Uint8List rom) => rom.length == 0x1000000 && _at(rom, _off(_sites[0]), _bl(_sites[0], _code));

/// The nanny can go into this ROM (or is already in it).
bool nannyCan(Uint8List rom) {
  if (!isParadiseImage(rom) || edition(rom)?.id != 5) return false;
  return _sites.every((s) => _at(rom, _off(s), _bl(s, _time)) || _at(rom, _off(s), _bl(s, _code)));
}

/// The ROM without the nanny (the same ROM if it has none). The menu must be out first: it keeps
/// its own copy of the home screens' handlers.
Uint8List nannyStrip(Uint8List rom) {
  if (!nannyHas(rom)) return rom;
  final out = Uint8List.fromList(rom);
  out.fillRange(_off(_code), _off(_code) + _room, 0xFF);
  for (final s in _sites) {
    out.setAll(_off(s), _bl(s, _time));
  }
  for (final (row, game, ours) in _screens) {
    final o = _scenes + _row * row + 8;
    if (u32(out, o) == ours) w32(out, o, game);
  }
  return out;
}

/// The ROM with the nanny's [code] in it. Every place is checked first; a ROM that does not look
/// as expected is left alone with a StateError.
Uint8List nannyApply(Uint8List rom, Uint8List code) {
  if (!nannyCan(rom)) throw StateError('the nanny is made for the Tropical game only');
  final out = Uint8List.fromList(nannyStrip(rom));
  final at = _off(_code);
  if (code.length > _room) throw StateError('the nanny program is too big');
  for (var i = at; i < at + _room; i++) {
    if (out[i] != 0xFF) throw StateError('no free room for the nanny in this ROM');
  }
  for (final (row, game, _) in _screens) {
    if (u32(out, _scenes + _row * row + 8) != game) throw StateError('this Tropical version is not the one the nanny was made for');
  }
  out.setAll(at, code);
  for (final s in _sites) {
    out.setAll(_off(s), _bl(s, _code));
  }
  for (final (row, _, ours) in _screens) {
    w32(out, _scenes + _row * row + 8, ours);
  }
  return out;
}
