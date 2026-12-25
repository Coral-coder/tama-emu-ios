import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tama_tools/paramix/bytes.dart';
import 'package:tama_tools/paramix/edition.dart';
import 'package:tama_tools/paramix/nanny.dart';

// A made-up image with only the places the nanny looks at.
Uint8List fakeTropical() {
  final r = Uint8List(0x1000000)..fillRange(0, 0x1000000, 0xFF);
  r.setAll(0, ascii('SONIXDEV'));
  const id = 5, idPage = 0xD29000, k = 0x96CB83B8 - id;
  w32(r, idPage, id);
  w32(r, idPage + 0xFF8, k);
  w32(r, idPage + 0xFFC, ~k & 0xFFFFFFFF);
  // the two calls into the time processing, as the game has them
  r.setAll(0x1001309c - 0x10000000 + 0x11000, [0x00, 0xF0, 0x0E, 0xFA]);
  r.setAll(0x100130de - 0x10000000 + 0x11000, [0x00, 0xF0, 0xED, 0xF9]);
  const handlers = [0x1001B301, 0x1001B689, 0x1001AAD9, 0x1001AAD9, 0x10019F5D, 0x1001A401];
  for (var i = 0; i < handlers.length; i++) {
    w32(r, 0xA5830 + 28 * (28 + i) + 8, handlers[i]);
  }
  w32(r, 0xA5830 + 28 * 74 + 8, 0x10014DBD);
  return r;
}

void main() {
  final code = File('assets/paramix/nanny_tropical.bin').readAsBytesSync();

  test('the nanny goes into a Tropical ROM and comes out without a trace', () {
    final rom = fakeTropical();
    expect(edition(rom)?.name, 'Tropical');
    expect(nannyCan(rom), isTrue);
    expect(nannyHas(rom), isFalse);
    final with1 = nannyApply(rom, code);
    expect(nannyHas(with1), isTrue);
    expect(nannyCan(with1), isTrue);
    expect(nannyApply(with1, code), with1);
    expect(nannyStrip(with1), rom);
    expect(identical(nannyStrip(rom), rom), isTrue);
  });

  test('a ROM that does not look as expected is left alone', () {
    final other = fakeTropical();
    other[0x1001309c - 0x10000000 + 0x11000] ^= 1;
    expect(nannyCan(other), isFalse);
    expect(() => nannyApply(other, code), throwsStateError);
    final taken = fakeTropical();
    taken[0x100FFA00 - 0x10000000 + 0x11000 + 100] = 0;
    expect(() => nannyApply(taken, code), throwsStateError);
    final moved = fakeTropical();
    w32(moved, 0xA5830 + 28 * 30 + 8, 0x10012345);
    expect(() => nannyApply(moved, code), throwsStateError);
    expect(nannyCan(Uint8List(16)), isFalse);
  });
}
