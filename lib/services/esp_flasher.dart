import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import 'serial/transport.dart';

/// Writes a firmware image to an ESP32 over its USB serial port, as esptool does it with the
/// chip's own boot loader (no stub): reset into the loader with DTR and RTS, sync, a faster
/// speed, the image sent deflated, an MD5 over what was written, reset.
class EspFlasher {
  EspFlasher(this.port);
  final SerialTransport port;

  final BytesBuilder _in = BytesBuilder(copy: false);
  StreamSubscription<Uint8List>? _sub;
  Completer<void>? _more;

  /// The chip the loader named, e.g. "ESP32-S3".
  String chip = '?';
  bool _extra = false; // this chip's "begin" carries one more word

  static const _magic = {
    0x00f01d83: 'ESP32',
    0x000007c6: 'ESP32-S2',
    0x00000009: 'ESP32-S3',
    0x6921506f: 'ESP32-C3',
    0x1b31506f: 'ESP32-C3',
    0x4881606f: 'ESP32-C3',
    0x4361606f: 'ESP32-C3',
    0x2ce0806f: 'ESP32-C6',
  };

  void _listen() {
    _sub ??= port.input.listen((d) {
      _in.add(d);
      final m = _more;
      _more = null;
      m?.complete();
    });
  }

  Future<void> close() async {
    await _sub?.cancel();
    _sub = null;
  }

  // ---- SLIP frames ----
  Uint8List _slip(List<int> d) {
    final o = BytesBuilder()..addByte(0xC0);
    for (final b in d) {
      if (b == 0xC0) {
        o.add([0xDB, 0xDC]);
      } else if (b == 0xDB) {
        o.add([0xDB, 0xDD]);
      } else {
        o.addByte(b);
      }
    }
    o.addByte(0xC0);
    return o.takeBytes();
  }

  final List<int> _raw = [];

  /// The next frame, or null after [ms].
  Future<Uint8List?> _frame(int ms) async {
    final end = DateTime.now().add(Duration(milliseconds: ms));
    while (true) {
      _raw.addAll(_in.takeBytes());
      final a = _raw.indexOf(0xC0);
      if (a >= 0) {
        final b = _raw.indexOf(0xC0, a + 1);
        if (b > a) {
          final body = _raw.sublist(a + 1, b);
          _raw.removeRange(0, b + 1);
          if (body.isEmpty) {
            _raw.insert(0, 0xC0); // two frames back to back
            continue;
          }
          final o = BytesBuilder();
          for (var i = 0; i < body.length; i++) {
            if (body[i] == 0xDB && i + 1 < body.length) {
              o.addByte(body[i + 1] == 0xDC ? 0xC0 : 0xDB);
              i++;
            } else {
              o.addByte(body[i]);
            }
          }
          return o.takeBytes();
        }
      } else {
        _raw.clear();
      }
      final left = end.difference(DateTime.now()).inMilliseconds;
      if (left <= 0) return null;
      final c = _more = Completer<void>();
      await c.future.timeout(Duration(milliseconds: left), onTimeout: () {});
    }
  }

  static Uint8List _u32(List<int> v) {
    final d = ByteData(4 * v.length);
    for (var i = 0; i < v.length; i++) {
      d.setUint32(4 * i, v[i] & 0xFFFFFFFF, Endian.little);
    }
    return d.buffer.asUint8List();
  }

  /// A command and its answer: (value, data). Throws when the loader says no or stays silent.
  Future<(int, Uint8List)> _cmd(int op, List<int> data, {int check = 0, int ms = 3000, bool mayFail = false}) async {
    final head = ByteData(8)
      ..setUint8(0, 0)
      ..setUint8(1, op)
      ..setUint16(2, data.length, Endian.little)
      ..setUint32(4, check, Endian.little);
    await port.write(_slip([...head.buffer.asUint8List(), ...data]));
    final end = DateTime.now().add(Duration(milliseconds: ms));
    while (true) {
      final left = end.difference(DateTime.now()).inMilliseconds;
      final f = left > 0 ? await _frame(left) : null;
      if (f == null) throw 'the chip does not answer (command 0x${op.toRadixString(16)})';
      if (f.length < 8 || f[0] != 1 || f[1] != op) continue;
      final value = ByteData.sublistView(f, 4, 8).getUint32(0, Endian.little);
      final body = Uint8List.sublistView(f, 8);
      // the loader's own answer ends with four status bytes: the first says whether it failed
      if (!mayFail && body.length >= 4 && body[body.length - 4] != 0) {
        throw 'the chip refused command 0x${op.toRadixString(16)} (error ${body[body.length - 3]})';
      }
      return (value, body);
    }
  }

  static int _sum(List<int> d) {
    var c = 0xEF;
    for (final b in d) {
      c ^= b;
    }
    return c;
  }

  /// Puts the chip into its boot loader: the usual DTR/RTS dance of a USB serial chip first,
  /// then the one of the chips with their own USB port.
  Future<void> _enter(bool usbJtag) async {
    Future<void> s(bool dtr, bool rts, int ms) async {
      await port.setSignals(dtr: dtr, rts: rts);
      await Future<void>.delayed(Duration(milliseconds: ms));
    }

    if (!usbJtag) {
      await s(false, true, 120); // EN low
      await s(true, false, 60); // IO0 low, EN high
      await s(false, false, 60);
    } else {
      await s(false, false, 100);
      await s(true, false, 100);
      await s(true, true, 20);
      await s(false, true, 100);
      await s(false, false, 100);
    }
  }

  /// Reset into the loader and sync with it. Fills [chip].
  Future<void> connect(void Function(String) say) async {
    _listen();
    await port.setBaud(115200);
    for (var round = 0; round < 6; round++) {
      await _enter(round.isOdd);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      _in.takeBytes();
      _raw.clear();
      for (var t = 0; t < 6; t++) {
        try {
          await _cmd(0x08, [0x07, 0x07, 0x12, 0x20, ...List.filled(32, 0x55)], ms: 250, mayFail: true);
          // the loader answers a sync several times over
          while (await _frame(120) != null) {}
          final (magic, _) = await _cmd(0x0A, _u32([0x40001000]), mayFail: true);
          chip = _magic[magic] ?? 'chip 0x${magic.toRadixString(16)}';
          _extra = chip != 'ESP32';
          say('Boot loader of $chip answers.');
          return;
        } catch (_) {
          // again
        }
      }
    }
    throw 'The chip did not go into its boot loader. Hold its BOOT (PRG) button, press RST shortly, let BOOT go, and try again.';
  }

  /// Writes [image] at [offset] and restarts the chip.
  Future<void> flash(Uint8List image, int offset, void Function(String) say, void Function(double) progress) async {
    // faster first: what a USB serial chip does without trouble
    const fast = 460800;
    try {
      await _cmd(0x0F, _u32([fast, 0]), ms: 1000);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      await port.setBaud(fast);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      _in.takeBytes();
      _raw.clear();
      await _cmd(0x0A, _u32([0x40001000]), ms: 800, mayFail: true);
    } catch (_) {
      await port.setBaud(115200);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      _in.takeBytes();
      _raw.clear();
    }
    // the flash chip: attach it and tell its size (4 MB is what these boards have at least)
    await _cmd(0x0D, _u32([0, 0]));
    await _cmd(0x0B, _u32([0, 4 * 1024 * 1024, 0x10000, 0x1000, 0x100, 0xFFFF]));
    // to a multiple of four, as the loader's MD5 and the image want it
    final pad = (4 - image.length % 4) % 4;
    final img = pad == 0 ? image : Uint8List.fromList([...image, ...List.filled(pad, 0xFF)]);
    final packed = Uint8List.fromList(ZLibEncoder(level: 9).convert(img));
    const block = 0x400;
    final blocks = (packed.length + block - 1) ~/ block;
    say('Erasing …');
    await _cmd(0x10, _u32([img.length, blocks, block, offset, if (_extra) 0]), ms: 60000);
    say('Writing ${(img.length / 1024).round()} KB (${(packed.length / 1024).round()} KB packed) …');
    for (var i = 0; i < blocks; i++) {
      final part = packed.sublist(i * block, (i + 1) * block > packed.length ? packed.length : (i + 1) * block);
      await _cmd(0x11, [..._u32([part.length, i, 0, 0]), ...part], check: _sum(part), ms: 20000);
      progress((i + 1) / blocks);
    }
    say('Checking …');
    final (_, md) = await _cmd(0x13, _u32([offset, img.length, 0, 0]), ms: 60000);
    final got = md.length >= 36 ? ascii.decode(md.sublist(0, 32), allowInvalid: true).toLowerCase() : '';
    final want = crypto.md5.convert(img).toString();
    if (got != want) throw 'what the chip holds now is not the firmware (the check sum differs). Try again.';
    try {
      await _cmd(0x12, _u32([1]), ms: 2000, mayFail: true);
    } catch (_) {
      // some loaders restart without an answer
    }
    // out of the loader: EN low and high again
    await port.setSignals(dtr: false, rts: true);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    await port.setSignals(dtr: false, rts: false);
    say('Done: the board restarts with the new firmware.');
  }
}
