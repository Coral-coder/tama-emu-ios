import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tama_tools/paramix/bytes.dart';
import 'package:tama_tools/paramix/flash.dart' show startCodeInClear;

// A load table as a Paradise ROM has it: startup code at 0x1000, 64 KB, marked scrambled, its sum
// made over the clear code.
Uint8List rom({required bool scrambled}) {
  final d = Uint8List(0x20000);
  d.setAll(0, 'SONIXDEV'.codeUnits);
  final code = Uint8List.fromList(List.generate(0x10000, (i) => (i * 7 + i ~/ 256) & 255));
  w32(d, 0x08, 0x13);
  w32(d, 0x10, 0x60001000);
  w32(d, 0x14, 0x10000);
  w32(d, 0x24, crc32(code));
  d.setAll(0x1000, scrambled ? Uint8List.fromList([for (final b in code) b ^ 0x5A]) : code);
  return d;
}

void main() {
  test('a ROM with its startup code in clear under a scrambled table is told apart', () {
    expect(startCodeInClear(rom(scrambled: true)), isFalse);
    expect(startCodeInClear(rom(scrambled: false)), isTrue);
    // a ROM kept in clear on purpose says so in its table
    final clear = rom(scrambled: false);
    w32(clear, 0x08, 0x12);
    expect(startCodeInClear(clear), isFalse);
  });
}
