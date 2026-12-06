import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'app_state.dart';
import 'serial/ble_transport.dart';
import 'serial/serial_hub.dart';
import 'serial/tcp_transport.dart';

/// The adapter to the toy (tama-iCOM, or any Tama Bridge), found without asking: by its cable
/// first (the adapter as a USB network card is always 192.168.7.1), else over Bluetooth (the one
/// used last when it is there, else the nearest).
class ICom extends ChangeNotifier {
  ICom._();
  static final ICom instance = ICom._();

  static const cableHost = '192.168.7.1';
  static const _port = 23;

  /// What is going on, for the pages that show it ('' when nothing is).
  String note = '';
  bool looking = false;
  Timer? _timer;
  bool _cableTry = false;
  DateTime _lastBle = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _quiet = DateTime.fromMillisecondsSinceEpoch(0);

  /// The user closed the connection or is choosing one by hand: nothing is connected by itself
  /// for a while.
  void holdOff([int seconds = 45]) => _quiet = DateTime.now().add(Duration(seconds: seconds));
  bool get _held => DateTime.now().isBefore(_quiet);

  SerialHub get _hub => SerialHub.instance;

  void _say(String s) {
    note = s;
    notifyListeners();
  }

  /// While the app is in front: the cable is looked for every few seconds (a look takes well
  /// under a second and nothing when the adapter is not there).
  void start() {
    _timer ??= Timer.periodic(const Duration(seconds: 4), (_) => cable());
    cable();
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// Connects by the cable when the adapter answers there. True when a connection stands.
  Future<bool> cable() async {
    if (_hub.connected) return true;
    if (_cableTry || _held) return false;
    _cableTry = true;
    try {
      final t = await TcpTransport.connect(cableHost, _port, timeout: const Duration(milliseconds: 700));
      if (_hub.connected) {
        await t.close();
      } else {
        await _hub.attach(t);
        _say('tama-iCOM on its cable');
      }
      return true;
    } catch (_) {
      return false;
    } finally {
      _cableTry = false;
    }
  }

  /// The whole search: cable, then Bluetooth. True when a connection stands afterwards.
  Future<bool> find() async {
    if (_hub.connected) return true;
    if (await cable()) return true;
    if (looking || _held) return false;
    // not again right after a search that found nothing
    if (DateTime.now().difference(_lastBle).inSeconds < 6) return false;
    looking = true;
    _say('Looking for the adapter over Bluetooth …');
    StreamSubscription<List<ScanResult>>? sub;
    try {
      if (await FlutterBluePlus.isSupported == false) return false;
      if (await FlutterBluePlus.adapterState.first.timeout(const Duration(seconds: 2), onTimeout: () => BluetoothAdapterState.unknown) == BluetoothAdapterState.off) {
        _say('Bluetooth is off, and no cable: nothing to connect to.');
        return false;
      }
      final last = AppState.instance.prefs.getString('icomBle');
      ScanResult? best;
      final found = Completer<ScanResult?>();
      sub = FlutterBluePlus.onScanResults.listen((rs) {
        for (final r in rs) {
          if (r.device.remoteId.str == last && !found.isCompleted) found.complete(r);
          if (best == null || r.rssi > best!.rssi) best = r;
        }
      });
      await FlutterBluePlus.startScan(withServices: [BleTransport.nusService], timeout: const Duration(seconds: 6));
      // the one used last at once; any other after a moment, the nearest of those seen
      var pick = await found.future.timeout(const Duration(milliseconds: 2500), onTimeout: () => null);
      if (pick == null) {
        for (var i = 0; i < 14 && best == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
        pick = best;
      }
      try {
        await FlutterBluePlus.stopScan();
      } catch (_) {}
      if (pick == null) {
        _say('No adapter found. Plug its cable in, or switch it on.');
        return false;
      }
      if (_hub.connected) return true; // the cable came in meanwhile
      final name = pick.device.platformName.isNotEmpty ? pick.device.platformName : 'the adapter';
      _say('Connecting to $name …');
      await _hub.attach(await BleTransport.connect(pick.device));
      await AppState.instance.prefs.setString('icomBle', pick.device.remoteId.str);
      _say('$name over Bluetooth');
      return true;
    } catch (e) {
      _say('Bluetooth: $e');
      return false;
    } finally {
      await sub?.cancel();
      _lastBle = DateTime.now();
      looking = false;
      notifyListeners();
    }
  }
}
