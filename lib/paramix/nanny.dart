// The nanny in the toy's ROM: a few hundred bytes of our own code (tool/nanny_mod) that run with
// the game's clock and hire the sitter, clean, feed and play as set on the toy's Nanny page.
// Each game keeps things in its own places, so each has its own build of it.
import 'dart:typed_data';

import 'bytes.dart';
import 'edition.dart';

// The code sits in the unused end of the last page before the picture archive (flash 0x110A00): the
// menu and the field switch look for free pages below it, so it must not take one of those.
const int _code = 0x100FFA00, _room = 0x600, _row = 28;

/// Where a game has what the nanny is hooked to.
class _Game {
  const _Game(this.asset, {required this.sites, required this.time, required this.scenes, required this.screens});
  final String asset;
  final List<int> sites; // the two calls in the game's time processing that go through the nanny first
  final int time; // what they call
  final int scenes; // the scene table (flash offset)
  // (scene table row, the game's update handler, the nanny's step in front of it)
  final List<(int, int, int)> screens;
}

const int _home = _code + 0x21, _space = _code + 0x41, _field = _code + 0x61, _cell = _code + 0x81, _field2 = _code + 0xA1,
    _dead = _code + 0xC1, _galaxy = _code + 0xE1, _sitter = _code + 0x101;

const Map<String, _Game> _games = {
  // Land, Water, Sky
  'gen1': _Game('nanny_gen1.bin', sites: [0x10011408, 0x1001144a], time: 0x10011800, scenes: 0x8CFE4, screens: [
    (28, 0x10017B39, _home),
    (29, 0x10017EC1, _space),
    (30, 0x1001732D, _field),
    (31, 0x1001732D, _field),
    (32, 0x10016C65, _cell),
    (62, 0x10016789, _sitter), // the screen while the sitter is there
    (71, 0x100130E1, _dead), // the farewell after a death
  ]),
  // Jade Forest
  'jade': _Game('nanny_jade.bin', sites: [0x10011580, 0x100115c2], time: 0x100119a0, scenes: 0x92280, screens: [
    (28, 0x100183BD, _home),
    (29, 0x10018745, _space),
    (30, 0x10017BB1, _field),
    (31, 0x10017BB1, _field),
    (32, 0x100174E9, _cell),
    (63, 0x10016A89, _sitter),
    (72, 0x100132A9, _dead),
  ]),
  // Tropical, Glacier
  'gen3': _Game('nanny_gen3.bin', sites: [0x1001309c, 0x100130de], time: 0x100134bc, scenes: 0xA5830, screens: [
    (28, 0x1001B301, _home),
    (29, 0x1001B689, _space),
    (30, 0x1001AAD9, _field),
    (31, 0x1001AAD9, _field),
    (32, 0x10019F5D, _cell),
    (33, 0x1001A401, _field2),
    (65, 0x10019359, _sitter),
    (74, 0x10014DBD, _dead),
  ]),
  // Neon Planets
  'neon': _Game('nanny_neon.bin', sites: [0x10013eec, 0x10013f2e], time: 0x1001433c, scenes: 0xA7560, screens: [
    (28, 0x1001C3ED, _home),
    (29, 0x1001C77D, _space),
    (30, 0x1001B745, _field),
    (31, 0x1001B745, _field),
    (32, 0x1001AB7D, _cell),
    (33, 0x1001B0A1, _field2),
    (34, 0x1001BB21, _galaxy),
    (68, 0x1001A4FD, _sitter),
    (77, 0x10015C3D, _dead),
  ]),
};

/// The nanny programs, by the name they are shipped under.
final List<String> nannyAssets = [for (final g in _games.values) g.asset];

_Game? _game(Uint8List rom) {
  if (!isParadiseImage(rom)) return null;
  final e = edition(rom);
  return e == null ? null : _games[e.profile.name];
}

/// The name of the nanny program made for this ROM (null: none is).
String? nannyAsset(Uint8List rom) => _game(rom)?.asset;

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
bool nannyHas(Uint8List rom) {
  final g = _game(rom);
  return g != null && _at(rom, _off(g.sites[0]), _bl(g.sites[0], _code));
}

/// The nanny can go into this ROM (or is already in it).
bool nannyCan(Uint8List rom) {
  final g = _game(rom);
  return g != null && g.sites.every((s) => _at(rom, _off(s), _bl(s, g.time)) || _at(rom, _off(s), _bl(s, _code)));
}

/// The ROM without the nanny (the same ROM if it has none). The menu must be out first: it keeps
/// its own copy of the home screens' handlers.
Uint8List nannyStrip(Uint8List rom) {
  if (!nannyHas(rom)) return rom;
  final g = _game(rom)!;
  final out = Uint8List.fromList(rom);
  out.fillRange(_off(_code), _off(_code) + _room, 0xFF);
  for (final s in g.sites) {
    out.setAll(_off(s), _bl(s, g.time));
  }
  for (final (row, game, ours) in g.screens) {
    final o = g.scenes + _row * row + 8;
    if (u32(out, o) == ours) w32(out, o, game);
  }
  return out;
}

/// The ROM with the nanny's [code] in it: the program [nannyAsset] names. Every place is checked
/// first; a ROM that does not look as expected is left alone with a StateError.
Uint8List nannyApply(Uint8List rom, Uint8List code) {
  if (!nannyCan(rom)) throw StateError('the nanny is not made for this game');
  final g = _game(rom)!;
  final out = Uint8List.fromList(nannyStrip(rom));
  final at = _off(_code);
  if (code.length > _room) throw StateError('the nanny program is too big');
  for (var i = at; i < at + _room; i++) {
    if (out[i] != 0xFF) throw StateError('no free room for the nanny in this ROM');
  }
  for (final (row, game, _) in g.screens) {
    if (u32(out, g.scenes + _row * row + 8) != game) throw StateError('this version of the game is not the one the nanny was made for');
  }
  out.setAll(at, code);
  for (final s in g.sites) {
    out.setAll(_off(s), _bl(s, _code));
  }
  for (final (row, _, ours) in g.screens) {
    w32(out, g.scenes + _row * row + 8, ours);
  }
  return out;
}
