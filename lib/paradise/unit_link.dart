import 'dart:async';
import 'dart:typed_data';

import '../services/serial/serial_hub.dart';
import 'paradise_machine.dart';

/// A game of the app on the serial connection (the USB adapter, or a Bluetooth / Wi-Fi serial
/// bridge) wired to the link port of a real Tamagotchi Paradise: TX to RX, RX to TX, GND, at
/// 460800 baud 8N1. The real unit sees another console.
///
/// The two consoles send each other lines and packets of up to 4 KB and wait for an answer to
/// each. On a real wire a packet comes in one run; through a bridge it comes in pieces with
/// pauses (Bluetooth: a piece every 10 to 30 ms), and the game runs its console time in slices,
/// so its own packets leave in pieces as well. Both are put together again here: what arrives
/// is handed to the game once the line has been quiet for a moment, and what the game sends
/// goes out once it has stopped sending, in one write.
class UnitLink extends ParadiseLink {
  UnitLink(this.m, this.hub) {
    m.linkClear();
    m.link = this;
    _speed = m.speed;
    m.speed = 1; // the toy's waits are in real time
    if (hub.baud != 460800) unawaited(hub.setBaud(460800));
    _sub = hub.input.listen(_arrived);
  }

  final ParadiseMachine m;
  final SerialHub hub;
  StreamSubscription<Uint8List>? _sub;
  int tx = 0, rx = 0;
  double _speed = 1;

  @override
  bool get realTime => true;

  // What the two say to each other, for finding where a playdate stops: lines as they are
  // (PKT n, ACK, CAN ...), data as its length, each with the time since the one before.
  final List<String> trace = [];
  DateTime _traceAt = DateTime.now();
  void _note(bool fromToy, Uint8List d) {
    final now = DateTime.now();
    final ms = now.difference(_traceAt).inMilliseconds;
    _traceAt = now;
    var text = '${d.length} bytes';
    if (d.length <= 40 && d.isNotEmpty && d.last == 0x0A && d.every((b) => b == 0x0D || b == 0x0A || (b >= 0x20 && b < 0x7F))) {
      text = String.fromCharCodes(d).trim();
    }
    trace.add('${ms.toString().padLeft(5)} ms  ${fromToy ? 'toy  →' : 'game →'} $text');
    if (trace.length > 400) trace.removeRange(0, 100);
  }

  /// The trace as text, with what the connection is.
  String get report => 'Link to a real toy over ${hub.transport?.kind ?? '?'} (${hub.transport?.label ?? 'closed'}), → $tx bytes, ← $rx bytes\n${trace.join('\n')}';

  // from the toy
  final BytesBuilder _in = BytesBuilder(copy: false);
  Timer? _inQuiet;
  DateTime? _inSince;

  // from the game
  final BytesBuilder _out = BytesBuilder(copy: false);
  int _outIdle = 0;

  /// How long the line has to be quiet before what came is taken as whole: longer over
  /// Bluetooth, where the pieces of one packet are further apart.
  int get _gapMs => hub.transport?.kind == 'BLE' ? 45 : 12;

  void _arrived(Uint8List d) {
    rx += d.length;
    _in.add(d);
    _inSince ??= DateTime.now();
    _inQuiet?.cancel();
    // never held for long: a line that does not go quiet is passed on as it is
    if (DateTime.now().difference(_inSince!).inMilliseconds > 1500) {
      _hand();
    } else {
      _inQuiet = Timer(Duration(milliseconds: _gapMs), _hand);
    }
  }

  void _hand() {
    _inQuiet?.cancel();
    _inSince = null;
    if (_in.isEmpty) return;
    final all = _in.takeBytes();
    _note(true, all);
    m.linkGive(all);
  }

  @override
  void pump() {
    if (!hub.connected) return;
    final x = m.linkTake();
    if (x.isNotEmpty) {
      _out.add(x);
      _outIdle = 0;
      // a short line (PKT, ACK) leaves at once; a packet is waited for until the game stops sending
      if (_out.length <= 64 && x.last == 0x0A) _send();
      return;
    }
    if (_out.isNotEmpty && ++_outIdle >= 2) _send();
  }

  void _send() {
    final all = _out.takeBytes();
    _outIdle = 0;
    tx += all.length;
    _note(false, all);
    unawaited(hub.write(all));
  }

  @override
  String get status => hub.connected
      ? 'Linked to the real unit (${hub.transport?.label}) · → $tx bytes, ← $rx bytes'
      : 'The serial connection is closed';

  @override
  Future<void> close() async {
    _inQuiet?.cancel();
    await _sub?.cancel();
    m.speed = _speed;
    if (m.link == this) m.link = null;
  }
}
