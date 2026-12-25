import 'dart:async';
import 'dart:typed_data';

import '../paramix/bytes.dart';
import '../paramix/flash.dart' show startCodeInClear, startCodeMessage;
import 'serial/transport.dart';

/// The app's side of the bridge's chip programmer (tool/esp32-bridge/chipprog.h): the toy's
/// flash chip on six wires to an ESP32, read and written directly. For a toy that no longer
/// starts and cannot be reached over its link port.
class ChipProgrammer {
  ChipProgrammer(this.port);
  final SerialTransport port;

  StreamSubscription<Uint8List>? _sub;
  final List<int> _rx = [];
  Completer<void>? _more;

  void _listen() {
    _sub ??= port.input.listen((d) {
      _rx.addAll(d);
      final m = _more;
      _more = null;
      m?.complete();
    });
  }

  Future<void> close() async {
    await _sub?.cancel();
    _sub = null;
  }

  /// One command and its answer: (status, payload). Throws when nothing valid comes back.
  Future<(int, Uint8List)> _ask(int cmd, int addr, List<int> payload, {int ms = 4000}) async {
    _listen();
    final f = Uint8List(10 + payload.length + 4);
    f[0] = 0xA5;
    f[1] = 0x54;
    f[2] = 0x50;
    f[3] = cmd;
    w32(f, 4, addr);
    f[8] = payload.length & 255;
    f[9] = payload.length >> 8;
    f.setAll(10, payload);
    w32(f, 10 + payload.length, crc32(f, 0, 10 + payload.length));
    _rx.clear();
    // (in pieces: a USB serial port takes a few hundred bytes at a time)
    for (var o = 0; o < f.length; o += port.chunk) {
      await port.write(Uint8List.sublistView(f, o, o + port.chunk > f.length ? f.length : o + port.chunk));
    }
    final end = DateTime.now().add(Duration(milliseconds: ms));
    while (true) {
      // an answer starts with 5A 'T' 'P'; the board's own text in between is skipped
      while (_rx.isNotEmpty && !(_rx[0] == 0x5A && (_rx.length < 2 || _rx[1] == 0x54) && (_rx.length < 3 || _rx[2] == 0x50))) {
        _rx.removeAt(0);
      }
      if (_rx.length >= 7) {
        final n = _rx[5] | (_rx[6] << 8);
        if (n > 4096) {
          _rx.removeAt(0);
          continue;
        }
        if (_rx.length >= 11 + n) {
          final b = Uint8List.fromList(_rx.sublist(0, 11 + n));
          if (crc32(b, 0, 7 + n) == u32(b, 7 + n) && b[3] == cmd) {
            _rx.removeRange(0, 11 + n);
            return (b[4], Uint8List.sublistView(b, 7, 7 + n));
          }
          _rx.removeAt(0);
          continue;
        }
      }
      final left = end.difference(DateTime.now()).inMilliseconds;
      if (left <= 0) throw 'The programmer does not answer. Is the firmware with the chip programmer on the board, and is this its USB port?';
      final c = _more = Completer<void>();
      await c.future.timeout(Duration(milliseconds: left), onTimeout: () {});
    }
  }

  /// Sets the pins up and asks the chip who it is: (JEDEC id, status register).
  Future<(int, int)> setup({required int cs, required int clk, required int mosi, required int miso, int khz = 2000}) async {
    final (st, p) = await _ask(1, 0, [cs, clk, mosi, miso, khz & 255, khz >> 8]);
    if (st != 0 || p.length != 4) throw 'The programmer refused the pins.';
    return ((p[0] << 16) | (p[1] << 8) | p[2], p[3]);
  }

  Future<Uint8List> read(int addr, int count) async {
    final (st, p) = await _ask(2, addr, [count & 255, count >> 8]);
    if (st != 0 || p.length != count) throw 'Reading at 0x${addr.toRadixString(16)} failed.';
    return p;
  }

  Future<int> crc(int addr, int count) async {
    final (st, p) = await _ask(3, addr, le32(count), ms: 20000);
    if (st != 0 || p.length != 4) throw 'No check sum at 0x${addr.toRadixString(16)}.';
    return u32(p, 0);
  }

  /// Writes one 4 KB sector. True when it was written, false when the chip already held it.
  Future<bool> writeSector(int addr, Uint8List data) async {
    for (var t = 0; t < 3; t++) {
      final (st, p) = await _ask(4, addr, data, ms: 8000);
      if ((st == 0 || st == 3) && p.length == 4 && u32(p, 0) == crc32(data, 0, 4096)) return st == 0;
    }
    throw 'Sector 0x${addr.toRadixString(16)} does not hold what was written. Check the wires; the chip may be write protected.';
  }

  Future<void> release() async {
    try {
      await _ask(5, 0, const [], ms: 1500);
    } catch (_) {}
  }

  /// A chip of 16 MB that answers sensibly: its id's last byte is the size (0x18: 2^24 bytes).
  static bool plausible(int id) => id != 0 && id != 0xFFFFFF && (id & 0xFF) == 0x18;

  static String name(int id) {
    final maker = switch (id >> 16) { 0xC2 => 'Macronix', 0xEF => 'Winbond', 0xC8 => 'GigaDevice', 0x20 => 'XMC / Micron', 0x0B => 'XTX', _ => 'maker 0x${(id >> 16).toRadixString(16)}' };
    return '$maker, id ${id.toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }

  /// The whole chip (16 MB).
  Future<Uint8List> dump(void Function(double) progress) async {
    final img = Uint8List(0x1000000);
    for (var a = 0; a < img.length; a += 4096) {
      img.setAll(a, await read(a, 4096));
      if (a % 0x10000 == 0) progress(a / img.length);
    }
    progress(1);
    return img;
  }

  /// Makes the chip hold [img]: 64 KB blocks are compared by their sums, and only the sectors
  /// of blocks that differ are sent (the board leaves a sector alone that already matches).
  /// Returns the number of sectors written.
  Future<int> write(Uint8List img, void Function(String phase, double) progress, {bool Function()? cancelled}) async {
    if (img.length != 0x1000000) throw 'The image must be 16 MB.';
    if (startCodeInClear(img)) throw startCodeMessage;
    final blocks = <int>[];
    for (var a = 0; a < img.length; a += 0x10000) {
      if (await crc(a, 0x10000) != crc32(img, a, 0x10000)) blocks.add(a);
      progress('compare', (a + 0x10000) / img.length);
    }
    var written = 0, done = 0;
    for (final b in blocks) {
      for (var a = b; a < b + 0x10000; a += 4096) {
        if (cancelled != null && cancelled()) throw 'Cancelled. The chip is part old, part new: write again before using the toy.';
        if (await writeSector(a, Uint8List.sublistView(img, a, a + 4096))) written++;
      }
      progress('write', ++done / blocks.length);
    }
    // the proof: every block once more
    for (var a = 0; a < img.length; a += 0x10000) {
      if (await crc(a, 0x10000) != crc32(img, a, 0x10000)) throw 'After writing, the chip differs at 0x${a.toRadixString(16)}. Write again.';
      progress('check', (a + 0x10000) / img.length);
    }
    return written;
  }
}
