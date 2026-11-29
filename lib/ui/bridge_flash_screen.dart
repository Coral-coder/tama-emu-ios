import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../services/app_state.dart';
import '../services/dongle.dart';
import '../services/esp_flasher.dart';
import '../services/native.dart';
import '../services/serial/usb_transport.dart';

/// The bridge's firmware onto an ESP32 board over USB, from the phone: the board plugged into
/// the phone (OTG), pick which board it is, and the newest firmware is fetched and written.
class BridgeFlashScreen extends StatefulWidget {
  const BridgeFlashScreen({super.key});

  @override
  State<BridgeFlashScreen> createState() => _BridgeFlashState();
}

class _BridgeFlashState extends State<BridgeFlashScreen> {
  /// (name in the releases, what to call it, the chip its boot loader names)
  static const _boards = [
    ('heltec-v3', 'Heltec WiFi LoRa 32 V3', 'ESP32-S3'),
    ('heltec-v4', 'Heltec WiFi LoRa 32 V4', 'ESP32-S3'),
    ('tlora-v161', 'LilyGO T-LoRa (T3) V1.6.1', 'ESP32'),
    ('esp32', 'ESP32 (plain board)', 'ESP32'),
    ('esp32s3', 'ESP32-S3 (plain board)', 'ESP32-S3'),
    ('esp32c3', 'ESP32-C3 (plain board)', 'ESP32-C3'),
    ('esp32c6', 'ESP32-C6 (plain board)', 'ESP32-C6'),
  ];

  List<UsbAdapter> _usb = [];
  Timer? _poll;
  String _board = 'heltec-v3';
  bool _busy = false;
  double? _progress;
  final List<String> _log = [];

  @override
  void initState() {
    super.initState();
    _board = AppState.instance.prefs.getString('flashBoard') ?? _board;
    _refresh();
    _poll = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!_busy) _refresh();
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final l = await UsbTransport.list();
      if (mounted) setState(() => _usb = l);
    } catch (_) {}
  }

  void _say(String s) {
    if (mounted) setState(() => _log.add(s));
  }

  Future<void> _flash(UsbAdapter a) async {
    if (_busy) return;
    final app = AppState.instance;
    setState(() {
      _busy = true;
      _log.clear();
      _progress = null;
    });
    await NativeBridge.keepScreenOn(true);
    UsbTransport? port;
    EspFlasher? esp;
    try {
      // the board is the app's serial connection right now? Let go of it first
      if (app.serial.connected) await app.serial.disconnect();
      _say('Looking for the newest firmware …');
      final fw = await Dongle.latestImage(_board);
      if (fw == null) throw 'No firmware found for this board (is the phone online?).';
      _say('Firmware ${fw.version} (build ${fw.build}), ${(fw.size / 1024).round()} KB. Downloading …');
      final client = HttpClient()..userAgent = 'Tama-app-updater';
      final Uint8List image;
      try {
        final res = await (await client.getUrl(Uri.parse(fw.url))).close();
        if (res.statusCode != 200) throw 'The download failed (${res.statusCode}).';
        final b = BytesBuilder(copy: false);
        await for (final c in res) {
          b.add(c);
        }
        image = b.takeBytes();
      } finally {
        client.close();
      }
      _say('Opening ${a.name} (Android asks for the permission once) …');
      port = await UsbTransport.open(a, 115200);
      esp = EspFlasher(port);
      await esp.connect(_say);
      final want = _boards.firstWhere((b) => b.$1 == _board).$3;
      if (esp.chip != want) {
        throw 'This board is an ${esp.chip}, the firmware picked is for an $want. Pick the right board above.';
      }
      await esp.flash(image, 0, _say, (p) {
        if (mounted) setState(() => _progress = p);
      });
      await app.prefs.setString('flashBoard', _board);
    } catch (e) {
      _say('Stopped: $e');
    } finally {
      await esp?.close();
      try {
        await port?.close();
      } catch (_) {}
      await NativeBridge.keepScreenOn(false);
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Flash a bridge over USB'),
        bottom: _busy ? PreferredSize(preferredSize: const Size.fromHeight(3), child: LinearProgressIndicator(value: _progress)) : null,
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 24), children: [
        if (!UsbTransport.supported || !Platform.isAndroid)
          const Card(child: ListTile(leading: Icon(Icons.info_outline), title: Text('This works on Android, with the board on a USB OTG cable.')))
        else ...[
          const Padding(padding: EdgeInsets.fromLTRB(4, 4, 4, 4), child: Text('1 · Which board is it?')),
          Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: DropdownButton<String>(
                isExpanded: true,
                underline: const SizedBox.shrink(),
                value: _board,
                items: [for (final b in _boards) DropdownMenuItem(value: b.$1, child: Text(b.$2))],
                onChanged: _busy ? null : (v) => setState(() => _board = v ?? _board),
              ),
            ),
          ),
          const Padding(padding: EdgeInsets.fromLTRB(4, 12, 4, 4), child: Text('2 · Plug it into the phone and tap it')),
          if (_usb.isEmpty)
            const Card(
              child: ListTile(
                leading: Icon(Icons.usb_off),
                title: Text('No USB device seen'),
                subtitle: Text('Use an OTG cable or adapter that carries data, and a USB cable that is not charge-only.'),
              ),
            ),
          for (final a in _usb)
            Card(
              child: ListTile(
                leading: const Icon(Icons.memory),
                title: Text(a.name),
                subtitle: Text('${a.driver} · tap to write the firmware'),
                enabled: !_busy,
                onTap: () => _flash(a),
              ),
            ),
          if (_log.isNotEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (_busy && _progress != null) Text('${(_progress! * 100).round()} %', style: const TextStyle(fontWeight: FontWeight.w700)),
                  for (final l in _log) Padding(padding: const EdgeInsets.only(top: 4), child: Text(l, style: const TextStyle(color: Colors.white70))),
                ]),
              ),
            ),
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 12, 4, 0),
            child: Text(
              'The whole board is written (boot loader and firmware), so this also works on an empty board or one with other software. '
              'The bridge\'s settings (name, Wi-Fi) start fresh. If the board does not go into its boot loader '
              'by itself: hold BOOT (PRG), press RST shortly, let BOOT go, then tap it again.',
              style: TextStyle(fontSize: 12, color: Colors.white54),
            ),
          ),
        ],
      ]),
    );
  }
}
