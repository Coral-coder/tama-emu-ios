import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tama_tools/paramix/bytes.dart';
import 'package:tama_tools/services/chip_programmer.dart';
import 'package:tama_tools/services/serial/transport.dart';

/// The bridge's chip programmer with a 16 MB chip behind it (chipprog.h, as far as the frames go).
class FakeBoard extends SerialTransport {
  final Uint8List chip = Uint8List(0x1000000)..fillRange(0, 0x1000000, 0xFF);
  final _out = StreamController<Uint8List>.broadcast();
  final List<int> _in = [];
  int writes = 0, same = 0;
  bool ready = false;

  @override
  String get label => 'fake';
  @override
  String get kind => 'USB';
  @override
  int get chunk => 300;
  @override
  Stream<Uint8List> get input => _out.stream;
  @override
  Future<void> close() async {}

  void _reply(int cmd, int status, List<int> p) {
    final f = Uint8List(11 + p.length);
    f.setAll(0, [0x5A, 0x54, 0x50, cmd, status, p.length & 255, p.length >> 8]);
    f.setAll(7, p);
    w32(f, 7 + p.length, crc32(f, 0, 7 + p.length));
    // with some of the board's own chatter in front, in two pieces
    scheduleMicrotask(() {
      _out.add(Uint8List.fromList([...'boot ok\r\n'.codeUnits, ...f.sublist(0, 5)]));
      _out.add(Uint8List.sublistView(f, 5));
    });
  }

  @override
  Future<void> write(Uint8List d) async {
    _in.addAll(d);
    if (_in.length < 10) return;
    final n = _in[8] | (_in[9] << 8);
    if (_in.length < 14 + n) return;
    final f = Uint8List.fromList(_in.sublist(0, 14 + n));
    _in.clear();
    expect(crc32(f, 0, 10 + n), u32(f, 10 + n));
    final cmd = f[3], a = u32(f, 4), p = Uint8List.sublistView(f, 10, 10 + n);
    if (cmd == 1) {
      ready = true;
      _reply(1, 0, [0xC2, 0x20, 0x18, 0x00]);
    } else if (!ready) {
      _reply(cmd, 0xFF, []);
    } else if (cmd == 2) {
      _reply(2, 0, chip.sublist(a, a + (p[0] | p[1] << 8)));
    } else if (cmd == 3) {
      _reply(3, 0, le32(crc32(chip, a, u32(p, 0))));
    } else if (cmd == 4) {
      var eq = true;
      for (var i = 0; i < 4096; i++) {
        if (chip[a + i] != p[i]) eq = false;
      }
      if (eq) {
        same++;
      } else {
        chip.setAll(a, p);
        writes++;
      }
      _reply(4, eq ? 3 : 0, le32(crc32(chip, a, 4096)));
    } else {
      _reply(cmd, 0, []);
    }
  }
}

void main() {
  test('a ROM goes onto the chip: only what differs, and it reads back', () async {
    final board = FakeBoard(), prog = ChipProgrammer(board);
    final (id, _) = await prog.setup(cs: 10, clk: 12, mosi: 11, miso: 13);
    expect(id, 0xC22018);
    expect(ChipProgrammer.plausible(id), isTrue);
    expect(ChipProgrammer.plausible(0xFFFFFF), isFalse);
    expect(ChipProgrammer.plausible(0), isFalse);

    // the chip holds something else in two places; the ROM has data in three blocks
    final r = Random(9), rom = Uint8List(0x1000000)..fillRange(0, 0x1000000, 0xFF);
    for (final a in [0x0, 0x1000, 0x234000, 0xFFF000]) {
      for (var i = 0; i < 4096; i++) {
        rom[a + i] = r.nextInt(256);
      }
    }
    board.chip.setAll(0x1000, rom.sublist(0x1000, 0x2000)); // this sector is right already
    board.chip.fillRange(0x500000, 0x501000, 0x11); // this one has to go
    final n = await prog.write(rom, (_, _) {});
    expect(board.chip, rom);
    expect(n, 4); // three new sectors and the one cleared
    expect(board.writes, 4);
    expect(await prog.read(0x234000, 4096), rom.sublist(0x234000, 0x235000));
    await prog.close();
  }, timeout: const Timeout(Duration(minutes: 3)));
}
