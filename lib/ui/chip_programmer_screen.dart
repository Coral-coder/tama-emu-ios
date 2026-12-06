import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/icom.dart';
import '../emu/rom_info.dart';
import '../paramix/edition.dart' show edition;
import '../paramix/emergency.dart' show paraLabPort;
import '../paramix/flash.dart' show paradiseBaud;
import '../services/app_state.dart';
import '../services/chip_programmer.dart';
import '../services/native.dart';
import '../services/rom_library.dart';
import '../services/serial/usb_transport.dart';
import 'hardware_screen.dart';

/// For a toy that no longer starts: its flash chip on six wires to an ESP32 with the bridge's
/// firmware (2.5 or later), read and written directly.
class ChipProgrammerScreen extends StatefulWidget {
  const ChipProgrammerScreen({super.key});

  @override
  State<ChipProgrammerScreen> createState() => _ChipProgrammerState();
}

class _ChipProgrammerState extends State<ChipProgrammerScreen> {
  AppState get app => AppState.instance;
  RomLibrary get lib => app.library;

  /// Pins that are free on the usual boards: (name, cs, clk, mosi, miso)
  static const _presets = [
    ('ESP32-S3 (mini, dev board)', 10, 12, 11, 13),
    ('ESP32 (classic)', 5, 18, 23, 19),
    ('ESP32-C3', 7, 4, 6, 5),
    ('ESP32-C6', 18, 19, 20, 21),
  ];
  int _preset = 0;
  late final _cs = TextEditingController(), _clk = TextEditingController(), _mosi = TextEditingController(), _miso = TextEditingController();
  int _khz = 2000;

  ChipProgrammer? _prog;
  int? _id;
  bool _busy = false, _cancel = false;
  String _phase = '';
  double? _progress;
  final List<String> _log = [];
  List<UsbAdapter> _usb = [];
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _preset = (app.prefs.getInt('chipPreset') ?? 0).clamp(0, _presets.length - 1);
    _fill();
    ICom.instance.holdOff(3600); // this page talks to the programmer, not to a toy's adapter
    app.serial.addListener(_changed);
    _refreshUsb();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) {
      if (!app.serial.connected && !_busy) _refreshUsb();
    });
  }

  @override
  void dispose() {
    ICom.instance.holdOff(0);
    _poll?.cancel();
    app.serial.removeListener(_changed);
    _prog?.close();
    for (final c in [_cs, _clk, _mosi, _miso]) {
      c.dispose();
    }
    super.dispose();
  }

  void _fill() {
    final p = _presets[_preset];
    _cs.text = '${p.$2}';
    _clk.text = '${p.$3}';
    _mosi.text = '${p.$4}';
    _miso.text = '${p.$5}';
  }

  void _changed() {
    if (!app.serial.connected) {
      _prog?.close();
      _prog = null;
      _id = null;
    }
    if (mounted) setState(() {});
  }

  Future<void> _refreshUsb() async {
    if (!UsbTransport.supported) return;
    try {
      final l = await UsbTransport.list();
      if (mounted) setState(() => _usb = l);
    } catch (_) {}
  }

  Future<void> _openUsb(UsbAdapter a) async {
    try {
      await app.serial.attach(await UsbTransport.open(a, paradiseBaud));
    } catch (e) {
      _say('USB: $e');
    }
  }

  void _say(String s) {
    if (mounted) setState(() => _log.add(s));
  }

  Future<void> _task(String what, Future<void> Function() f) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _cancel = false;
      _phase = what;
      _progress = null;
    });
    await NativeBridge.keepAlive(true, title: 'Tama', text: what);
    try {
      await f();
    } catch (e) {
      _say('Stopped: $e');
    } finally {
      if (!(app.backgroundRun && (app.games.isNotEmpty || app.machine != null))) await NativeBridge.keepAlive(false);
      if (mounted) {
        setState(() {
          _busy = false;
          _phase = '';
          _progress = null;
        });
      }
    }
  }

  /// Sets the pins up and reads the chip's id. Null when the chip does not answer as one of 16 MB.
  Future<ChipProgrammer?> _connect() async {
    final t = app.serial.transport;
    if (t == null) {
      _say('Connect the ESP32 first (its USB port, or over Wi-Fi to port 2324).');
      return null;
    }
    final pins = [for (final c in [_cs, _clk, _mosi, _miso]) int.tryParse(c.text.trim())];
    if (pins.contains(null) || pins.toSet().length != 4) {
      _say('Four different pin numbers are needed.');
      return null;
    }
    _prog ??= ChipProgrammer(t);
    final (id, status) = await _prog!.setup(cs: pins[0]!, clk: pins[1]!, mosi: pins[2]!, miso: pins[3]!, khz: _khz);
    _id = id;
    if (!ChipProgrammer.plausible(id)) {
      _say('The chip does not answer as a 16 MB flash (it says ${id.toRadixString(16).padLeft(6, '0').toUpperCase()}). '
          '${id == 0 || id == 0xFFFFFF ? 'Nothing comes back: check every wire, the 3.3 V and ground, and that the toy\'s reset is held down. ' : 'That looks like a bad contact or the toy\'s processor talking at the same time. '}'
          'Nothing is written.');
      return null;
    }
    _say('Chip found: ${ChipProgrammer.name(id)}${status & 0x3C != 0 ? ' (write protected: that is lifted when writing)' : ''}.');
    await app.prefs.setInt('chipPreset', _preset);
    return _prog;
  }

  Future<void> _readId() => _task('Asking the chip', () async {
        await _connect();
      });

  Future<void> _backup() => _task('Reading the chip', () async {
        final p = await _connect();
        if (p == null) return;
        final img = await p.dump((v) {
          if (mounted) setState(() => _progress = v);
        });
        final now = DateTime.now();
        String two(int v) => v.toString().padLeft(2, '0');
        final e = await lib.import(img, 'Chip backup ${now.year}-${two(now.month)}-${two(now.day)} ${two(now.hour)}${two(now.minute)}.bin', note: 'read from the toy\'s chip');
        _say('The chip\'s 16 MB are in your ROMs as "${e.name}".');
      });

  Future<void> _write() async {
    final roms = lib.entries.where((e) => e.kind == RomKind.paradise).toList();
    final pick = await showModalBottomSheet<RomEntry>(
      context: context,
      builder: (c) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          const ListTile(title: Text('Which ROM goes onto the chip?'), subtitle: Text('Pick the game this toy is: its own original ROM brings it back.')),
          for (final r in roms) ListTile(leading: const Icon(Icons.memory), title: Text(r.name), subtitle: r.note == null ? null : Text(r.note!), onTap: () => Navigator.pop(c, r)),
        ]),
      ),
    );
    if (pick == null || !mounted) return;
    final img = await lib.bytes(pick);
    if (edition(img) == null && !paraLabPort(img)) {
      _say('${pick.name} is not a ROM for the Paradise toy: not written.');
      return;
    }
    if (!mounted) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Write the chip?'),
        content: Text('${pick.name} replaces everything on the toy\'s chip, the save too. Keep the wires and the reset button as they are until it says done.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Write')),
        ],
      ),
    );
    if (yes != true) return;
    await _task('Writing the chip', () async {
      final p = await _connect();
      if (p == null) return;
      final n = await p.write(img, (phase, v) {
        if (mounted) {
          setState(() {
            _phase = switch (phase) { 'compare' => 'Looking what differs', 'write' => 'Writing', _ => 'Checking' };
            _progress = v;
          });
        }
      }, cancelled: () => _cancel);
      await p.release();
      _say('Done: $n sectors written, the whole chip checked against ${pick.name}. Take the wires off, put the batteries in and press reset.');
      unawaited(NativeBridge.notify('Chip programmer', 'Done: the chip holds ${pick.name}.'));
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = app.serial.transport;
    Widget pin(String label, TextEditingController c) => Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: TextField(controller: c, enabled: !_busy, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: label, isDense: true)),
          ),
        );
    return Scaffold(
      appBar: AppBar(
        title: const Text('Chip programmer'),
        bottom: _busy ? PreferredSize(preferredSize: const Size.fromHeight(3), child: LinearProgressIndicator(value: _progress)) : null,
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 24), children: [
        const Card(
          child: Padding(
            padding: EdgeInsets.all(12),
            child: Text(
              'For a toy that no longer starts. Batteries out. Six wires from the chip\'s legs to the ESP32: '
              'leg 1 chip select, 2 data out, 4 ground, 5 data in, 6 clock, 8 to 3.3 V. Hold the toy\'s reset button down '
              '(tape it) so its own processor keeps off the wires. Then read the chip\'s name first: nothing is written before it answers right.',
            ),
          ),
        ),
        Card(
          child: ListTile(
            leading: Icon(t != null ? Icons.usb : Icons.usb_off, color: t != null ? Colors.greenAccent : Colors.white38),
            title: Text(t == null ? 'ESP32 not connected' : 'ESP32: ${t.label}'),
            subtitle: Text(t == null ? 'Its USB port into the phone, or tap for Wi-Fi (the bridge\'s address, port 2324).' : 'The firmware with the chip programmer is needed (the chip programmer page of the web flasher installs it).'),
            onTap: t == null ? () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const HardwareScreen())) : null,
            trailing: t != null && !_busy ? IconButton(icon: const Icon(Icons.close), onPressed: app.serial.disconnect) : null,
          ),
        ),
        if (t == null)
          for (final a in _usb)
            Card(child: ListTile(leading: const Icon(Icons.cable), title: Text('USB: ${a.name}'), subtitle: const Text('Tap to open it.'), onTap: () => _openUsb(a))),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('Which ESP32 pins the wires are on'),
              DropdownButton<int>(
                isExpanded: true,
                value: _preset,
                items: [for (var i = 0; i < _presets.length; i++) DropdownMenuItem(value: i, child: Text(_presets[i].$1))],
                onChanged: _busy
                    ? null
                    : (v) => setState(() {
                          _preset = v ?? 0;
                          _fill();
                        }),
              ),
              Row(children: [pin('Leg 1 · select', _cs), pin('Leg 6 · clock', _clk), pin('Leg 5 · data in', _mosi), pin('Leg 2 · data out', _miso)]),
              const SizedBox(height: 8),
              Row(children: [
                const Text('Speed'),
                const SizedBox(width: 12),
                DropdownButton<int>(
                  value: _khz,
                  items: const [
                    DropdownMenuItem(value: 500, child: Text('0.5 MHz (long or loose wires)')),
                    DropdownMenuItem(value: 2000, child: Text('2 MHz')),
                    DropdownMenuItem(value: 8000, child: Text('8 MHz (short wires)')),
                  ],
                  onChanged: _busy ? null : (v) => setState(() => _khz = v ?? 2000),
                ),
              ]),
            ]),
          ),
        ),
        FilledButton.icon(onPressed: t == null || _busy ? null : _readId, icon: const Icon(Icons.search), label: const Text('1 · Read the chip\'s name')),
        const SizedBox(height: 8),
        OutlinedButton.icon(
            onPressed: t == null || _busy || _id == null || !ChipProgrammer.plausible(_id!) ? null : _backup,
            icon: const Icon(Icons.download),
            label: const Text('2 · Keep what is on it (16 MB into my ROMs)')),
        const SizedBox(height: 8),
        OutlinedButton.icon(
            onPressed: t == null || _busy || _id == null || !ChipProgrammer.plausible(_id!) ? null : _write,
            icon: const Icon(Icons.upload),
            label: const Text('3 · Write a ROM onto the chip')),
        if (_busy)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Row(children: [
              Expanded(child: Text('$_phase${_progress != null ? '  ${(_progress! * 100).round()} %' : ' …'}', style: const TextStyle(fontWeight: FontWeight.w700))),
              TextButton(onPressed: () => setState(() => _cancel = true), child: const Text('Cancel')),
            ]),
          ),
        for (final l in _log.reversed) Padding(padding: const EdgeInsets.only(top: 6), child: Text(l, style: const TextStyle(color: Colors.white70))),
      ]),
    );
  }
}
