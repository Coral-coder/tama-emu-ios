import '../paramix/flash.dart';
import 'dongle.dart';
import 'serial/serial_hub.dart';

/// The toy's line at 2 Mbaud instead of 460800, when the adapter can follow: the Tama Bridge
/// (its speed is set over its settings channel) or a USB adapter. The flash app is asked first
/// and switches after its answer; then this side switches and says hello. When that fails both
/// go back (the flash app by itself, after three frames it cannot read).
class FastLink {
  static bool _fast = false;

  /// Both sides at 460800 again before a connection is made.
  static Future<void> reset(SerialHub hub) async {
    _fast = false;
    await _set(hub, paradiseBaud);
  }

  // not over Bluetooth: that carries about 25 KB/s, less than the line's 460800 baud already brings,
  // and a faster line only overruns the bridge
  static bool _can(SerialHub hub) => hub.transport?.kind != 'BLE' && ((hub.transport?.canSetBaud ?? false) || Dongle.instance.connected);

  static Future<void> _set(SerialHub hub, int baud) async {
    try {
      if (hub.transport?.canSetBaud ?? false) {
        await hub.setBaud(baud);
      } else if (Dongle.instance.connected) {
        await Dongle.instance.set({'baud': baud});
        await Future<void>.delayed(const Duration(milliseconds: 350));
      }
    } catch (_) {
      // the adapter keeps its speed
    }
  }

  /// Tries the faster speed. Returns the speed the line runs at afterwards.
  static Future<int> raise(SerialHub hub, Paradise dev) async {
    if (_fast || !_can(hub)) return _fast ? speedBaud : paradiseBaud;
    if (!await dev.speedUp()) return paradiseBaud;
    await _set(hub, speedBaud);
    for (var t = 0; t < 3; t++) {
      try {
        await dev.hello(1200);
        _fast = true;
        return speedBaud;
      } on FlashTimeout {
        // again
      }
    }
    // back: this side first, then hellos the flash app (still fast) cannot read, until it gives up
    await _set(hub, paradiseBaud);
    for (var t = 0; t < 8; t++) {
      try {
        await dev.hello(900);
        break;
      } on FlashTimeout {
        // it is still counting
      }
    }
    return paradiseBaud;
  }
}
