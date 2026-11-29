import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:tama_tools/services/esp_flasher.dart';
import 'package:tama_tools/services/serial/transport.dart';

/// An ESP32's boot loader as far as the flasher talks to it: SLIP frames, sync, registers,
/// deflated flash writes, MD5.
class FakeLoader extends SerialTransport {
  FakeLoader(this.magic);
  final int magic;
  final _out = StreamController<Uint8List>.broadcast();
  final List<int> _rx = [];
  final BytesBuilder _packed = BytesBuilder();
  Uint8List flash = Uint8List(0);
  int offset = -1, size = 0, baud = 0, beginWords = 0;
  bool reset = false;
  final List<int> ops = [];

  @override
  String get label => 'fake';
  @override
  String get kind => 'USB';
  @override
  bool get canSetBaud => true;
  @override
  Stream<Uint8List> get input => _out.stream;
  @override
  Future<void> setBaud(int b) async => baud = b;
  @override
  Future<void> setSignals({bool? dtr, bool? rts}) async {
    if (rts == true) reset = true;
  }

  @override
  Future<void> close() async {}

  void _answer(int op, int value, [List<int> data = const []]) {
    final body = [...data, 0, 0, 0, 0];
    final f = ByteData(8)
      ..setUint8(0, 1)
      ..setUint8(1, op)
      ..setUint16(2, body.length, Endian.little)
      ..setUint32(4, value, Endian.little);
    final raw = [...f.buffer.asUint8List(), ...body], o = <int>[0xC0];
    for (final b in raw) {
      if (b == 0xC0) {
        o.addAll([0xDB, 0xDC]);
      } else if (b == 0xDB) {
        o.addAll([0xDB, 0xDD]);
      } else {
        o.add(b);
      }
    }
    o.add(0xC0);
    scheduleMicrotask(() => _out.add(Uint8List.fromList(o)));
  }

  @override
  Future<void> write(Uint8List d) async {
    _rx.addAll(d);
    while (true) {
      final a = _rx.indexOf(0xC0);
      if (a < 0) return;
      final b = _rx.indexOf(0xC0, a + 1);
      if (b < 0) return;
      final esc = _rx.sublist(a + 1, b);
      _rx.removeRange(0, b + 1);
      final f = <int>[];
      for (var i = 0; i < esc.length; i++) {
        if (esc[i] == 0xDB) {
          f.add(esc[++i] == 0xDC ? 0xC0 : 0xDB);
        } else {
          f.add(esc[i]);
        }
      }
      if (f.length < 8) continue;
      final op = f[1], data = Uint8List.fromList(f.sublist(8));
      final w = ByteData.sublistView(data);
      ops.add(op);
      switch (op) {
        case 0x08:
          _answer(op, 0);
          _answer(op, 0);
        case 0x0A:
          _answer(op, magic);
        case 0x10:
          beginWords = data.length ~/ 4;
          size = w.getUint32(0, Endian.little);
          offset = w.getUint32(12, Endian.little);
          _answer(op, 0);
        case 0x11:
          final n = w.getUint32(0, Endian.little), part = data.sublist(16, 16 + n);
          var c = 0xEF;
          for (final x in part) {
            c ^= x;
          }
          expect(ByteData.sublistView(Uint8List.fromList(f), 4, 8).getUint32(0, Endian.little), c);
          _packed.add(part);
          _answer(op, 0);
        case 0x13:
          flash = Uint8List.fromList(zlib.decode(_packed.toBytes()));
          _answer(op, 0, crypto.md5.convert(flash).toString().codeUnits);
        default:
          _answer(op, 0);
      }
    }
  }
}

void main() {
  for (final (magic, name, words) in [(0x00f01d83, 'ESP32', 4), (0x9, 'ESP32-S3', 5)]) {
    test('an image goes onto an $name as its boot loader wants it', () async {
      final port = FakeLoader(magic), esp = EspFlasher(port);
      await esp.connect((_) {});
      expect(esp.chip, name);
      final r = Random(4), image = Uint8List.fromList([for (var i = 0; i < 70001; i++) i < 30000 ? 0xC0 + (i & 0x1B) : r.nextInt(256)]);
      var last = 0.0;
      await esp.flash(image, 0, (_) {}, (p) => last = p);
      expect(last, 1.0);
      expect(port.offset, 0);
      expect(port.beginWords, words);
      expect(port.size, 70004); // to a multiple of four
      expect(port.flash.sublist(0, image.length), image);
      expect(port.baud, 460800);
      expect(port.reset, isTrue);
      await esp.close();
    });
  }
}
