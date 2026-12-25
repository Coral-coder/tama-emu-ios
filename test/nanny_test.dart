import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tama_tools/paramix/bytes.dart';
import 'package:tama_tools/paramix/edition.dart';
import 'package:tama_tools/paramix/nanny.dart';

// Where each game has what the nanny looks at: the edition's page, its constant, the two calls into
// the time processing (their bytes), the scene table and the screens' own handlers.
const games = [
  ('Land', 1, 0xD49000, 0x70169E2C, [(0x10011408, [0x00, 0xF0, 0xFA, 0xF9]), (0x1001144a, [0x00, 0xF0, 0xD9, 0xF9])], 0x8CFE4,
      {28: 0x10017B39, 29: 0x10017EC1, 30: 0x1001732D, 31: 0x1001732D, 32: 0x10016C65, 62: 0x10016789, 71: 0x100130E1}),
  ('Jade Forest', 4, 0xD49000, 0x849633DB, [(0x10011580, [0x00, 0xF0, 0x0E, 0xFA]), (0x100115c2, [0x00, 0xF0, 0xED, 0xF9])], 0x92280,
      {28: 0x100183BD, 29: 0x10018745, 30: 0x10017BB1, 31: 0x10017BB1, 32: 0x100174E9, 63: 0x10016A89, 72: 0x100132A9}),
  ('Tropical', 5, 0xD29000, 0x96CB83B8, [(0x1001309c, [0x00, 0xF0, 0x0E, 0xFA]), (0x100130de, [0x00, 0xF0, 0xED, 0xF9])], 0xA5830,
      {28: 0x1001B301, 29: 0x1001B689, 30: 0x1001AAD9, 31: 0x1001AAD9, 32: 0x10019F5D, 33: 0x1001A401, 65: 0x10019359, 74: 0x10014DBD}),
  ('Neon Planets', 7, 0xD85000, 0x99431749, [(0x10013eec, [0x00, 0xF0, 0x26, 0xFA]), (0x10013f2e, [0x00, 0xF0, 0x05, 0xFA])], 0xA7560,
      {28: 0x1001C3ED, 29: 0x1001C77D, 30: 0x1001B745, 31: 0x1001B745, 32: 0x1001AB7D, 33: 0x1001B0A1, 34: 0x1001BB21, 68: 0x1001A4FD, 77: 0x10015C3D}),
];

int off(int a) => a - 0x10000000 + 0x11000;

// A made-up image with only the places the nanny looks at.
Uint8List fake((String, int, int, int, List<(int, List<int>)>, int, Map<int, int>) g) {
  final (_, id, idPage, c, calls, scenes, screens) = g;
  final r = Uint8List(0x1000000)..fillRange(0, 0x1000000, 0xFF);
  r.setAll(0, ascii('SONIXDEV'));
  w32(r, idPage, id);
  w32(r, idPage + 0xFF8, (c - id) & 0xFFFFFFFF);
  w32(r, idPage + 0xFFC, ~(c - id) & 0xFFFFFFFF);
  for (final (at, bytes) in calls) {
    r.setAll(off(at), bytes);
  }
  for (final e in screens.entries) {
    w32(r, scenes + 28 * e.key + 8, e.value);
  }
  return r;
}

void main() {
  for (final g in games) {
    final (name, _, _, _, calls, scenes, screens) = g;
    test('the nanny goes into a $name ROM and comes out without a trace', () {
      final rom = fake(g);
      expect(edition(rom)?.name, name);
      final code = File('assets/paramix/${nannyAsset(rom)}').readAsBytesSync();
      expect(nannyCan(rom), isTrue);
      expect(nannyHas(rom), isFalse);
      final with1 = nannyApply(rom, code);
      expect(nannyHas(with1), isTrue);
      expect(nannyCan(with1), isTrue);
      expect(nannyApply(with1, code), with1);
      expect(nannyStrip(with1), rom);
      expect(identical(nannyStrip(rom), rom), isTrue);
    });

    test('a $name ROM that does not look as expected is left alone', () {
      final code = File('assets/paramix/${nannyAsset(fake(g))}').readAsBytesSync();
      final other = fake(g);
      other[off(calls.first.$1)] ^= 1;
      expect(nannyCan(other), isFalse);
      expect(() => nannyApply(other, code), throwsStateError);
      final taken = fake(g);
      taken[off(0x100FFA00) + 100] = 0;
      expect(() => nannyApply(taken, code), throwsStateError);
      final moved = fake(g);
      w32(moved, scenes + 28 * screens.keys.first + 8, 0x10012345);
      expect(() => nannyApply(moved, code), throwsStateError);
    });
  }

  test('something that is no ROM gets no nanny', () {
    expect(nannyCan(Uint8List(16)), isFalse);
    expect(nannyAsset(Uint8List(16)), isNull);
  });
}
