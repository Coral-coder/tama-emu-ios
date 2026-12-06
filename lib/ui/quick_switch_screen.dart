import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/icom.dart';
import '../emu/rom_info.dart';
import '../paradise/paradise_core.dart';
import '../paramix/bytes.dart';
import '../paramix/edition.dart' show edition;
import '../paramix/emergency.dart';
import '../paramix/flash.dart';
import '../paramix/save_flow.dart' as sf;
import '../paramix/saves.dart';
import '../services/app_state.dart';
import '../services/fast_link.dart';
import '../services/native.dart';
import '../services/rom_library.dart';
import '../services/save_backups.dart';
import '../services/serial/usb_transport.dart';
import 'hardware_screen.dart';

/// Another game onto the toy in one go: the app sees which ROM the toy holds, keeps its save
/// under that ROM's name, writes the ROM you pick, puts back the save you last had with that
/// one, and sends the toy back to its game.
class QuickSwitchScreen extends StatefulWidget {
  const QuickSwitchScreen({super.key});

  @override
  State<QuickSwitchScreen> createState() => _QuickSwitchState();
}

class _QuickSwitchState extends State<QuickSwitchScreen> {
  AppState get app => AppState.instance;
  RomLibrary get lib => app.library;
  late final SaveBackups _store = SaveBackups(Directory('${lib.docs.path}/save_backups'));

  FlashLink? _link;
  Paradise? _dev;
  Uint8List? _flashApp, _hook;
  bool _busy = false, _emergency = true;
  String _phase = '';
  double? _progress;
  final List<String> _log = [];
  String? _onToy; // id of the library ROM the toy holds, once seen
  Map<String, SaveBackup> _kept = {};

  /// Where a ROM is told apart from the others: three blocks of its pictures and program.
  static const _marks = [0x020000, 0x200000, 0x800000];
  final Map<String, String> _prints = {};

  @override
  void initState() {
    super.initState();
    _emergency = app.prefs.getBool('qs_emergency3') ?? true;
    app.serial.addListener(_changed);
    _loadKept();
    _refreshUsb();
    _usbPoll = Timer.periodic(const Duration(seconds: 3), (_) {
      if (!app.serial.connected && !_busy) {
        _refreshUsb();
        ICom.instance.find(); // cable first, then Bluetooth: nothing to tap
      }
    });
    ICom.instance.addListener(_changed);
    ICom.instance.find();
  }

  // a USB adapter plugged into the phone: found and opened from here (Android asks for the
  // permission when it is opened)
  List<UsbAdapter> _usb = [];
  Timer? _usbPoll;
  String? _usbNote;

  Future<void> _refreshUsb() async {
    if (!UsbTransport.supported) return;
    try {
      final l = await UsbTransport.list();
      if (mounted) setState(() => _usb = l);
      if (l.length == 1 && !app.serial.connected && !_opening) await _openUsb(l.first);
    } catch (e) {
      if (mounted) setState(() => _usbNote = 'USB: $e');
    }
  }

  bool _opening = false;
  Future<void> _openUsb(UsbAdapter a) async {
    if (_opening) return;
    _opening = true;
    try {
      await app.serial.attach(await UsbTransport.open(a, paradiseBaud));
      app.serial.baud = paradiseBaud;
      if (mounted) setState(() => _usbNote = null);
    } catch (e) {
      if (mounted) setState(() => _usbNote = 'USB adapter ${a.name}: $e');
    } finally {
      _opening = false;
    }
  }

  @override
  void dispose() {
    _usbPoll?.cancel();
    ICom.instance.removeListener(_changed);
    app.serial.removeListener(_changed);
    _link?.dispose();
    super.dispose();
  }

  void _changed() {
    if (!app.serial.connected) {
      _link?.dispose();
      _link = null;
      _dev = null;
    }
    if (mounted) setState(() {});
  }

  List<RomEntry> get _roms => lib.entries.where((e) => e.kind == RomKind.paradise).toList();

  Future<void> _loadKept() async {
    final all = await _store.list();
    final m = <String, SaveBackup>{};
    for (final r in _roms) {
      final id = app.prefs.getString('qs_save_${r.id}');
      final b = all.where((x) => x.id == id).firstOrNull;
      if (b != null) m[r.id] = b;
    }
    if (mounted) setState(() => _kept = m);
  }

  void _say(String s) {
    if (mounted) setState(() => _log.add(s));
  }

  void _prog(String phase, int done, int total) {
    if (!mounted) return;
    setState(() {
      _phase = switch (phase) {
        'load' => 'Loading the flash app',
        'read' => 'Reading',
        'compare' => 'Looking what is on the toy',
        'write' => 'Writing',
        'check' => 'Checking',
        'prepare' => 'Preparing',
        _ => phase,
      };
      _progress = total > 0 ? (done / total).clamp(0.0, 1.0) : null;
    });
  }

  String _print(Uint8List rom) => [for (final a in _marks) crc32(rom, a, 0x10000).toRadixString(16)].join('-');

  Future<String> _printOfToy(Paradise dev) async => [for (final a in _marks) (await dev.crc(a, 0x10000)).toRadixString(16)].join('-');

  /// The library ROM with these marks (their marks are worked out once and remembered).
  Future<RomEntry?> _find(String print) async {
    for (final r in _roms) {
      var p = _prints[r.id] ?? app.prefs.getString('qs_print_${r.id}_${r.size}');
      if (p == null) {
        p = _print(await lib.bytes(r));
        await app.prefs.setString('qs_print_${r.id}_${r.size}', p);
      }
      _prints[r.id] = p;
      if (p == print) return r;
    }
    return null;
  }

  Future<Paradise> _connect() async {
    if (_dev != null) return _dev!;
    final hub = app.serial;
    _flashApp ??= (await rootBundle.load('assets/paramix/flashapp.bin')).buffer.asUint8List();
    _link?.dispose();
    final link = FlashLink(hub.input, hub.write);
    _link = link;
    await FastLink.reset(hub);
    final ble = hub.transport?.kind == 'BLE';
    final (dev, _) = await connectParadise(link, _flashApp!, _prog, readBlock: ble ? 1024 : null);
    _dev = dev;
    final baud = await FastLink.raise(hub, dev);
    if (baud != paradiseBaud) _say('The toy\'s line runs at $baud baud.');
    return dev;
  }

  /// The ROM with the way into the flash app by B and C, when it can take it.
  Future<Uint8List> _withKeys(RomEntry e, Uint8List rom) async {
    final tryOut = madeForTheToy(rom);
    if (!_emergency && !tryOut) return rom;
    _hook ??= (await rootBundle.load('assets/paramix/hook.bin')).buffer.asUint8List();
    if (hasEmergency(rom, _hook!)) return rom;
    final core = ParadiseCore.instance;
    if (core == null) return rom;
    // the first program in clear: what the core has in its program RAM right after loading
    final h = ParadiseHandle(core);
    try {
      if (h.load((await lib.romFile(e)).path, app.paradiseKey(e)) != 1) return rom;
      final plain = h.memRead(2, 0, 0x10000);
      final out = withEmergency(rom, plain, _hook!, toggle: tryOut);
      if (out == null && tryOut) throw 'This try-out ROM cannot take its way back into the flash screen: not written.';
      if (out == null) _say('This ROM cannot take the B and C way into the flash screen; written as it is.');
      if (out != null && tryOut) _say('A try-out ROM: if the screen stays dark, press reset once and the toy is in the flash screen again (reset again: the ROM).');
      return out ?? rom;
    } finally {
      h.dispose();
    }
  }

  Future<void> _switch(RomEntry next) async {
    if (_busy) return;
    if (!app.serial.connected && !await ICom.instance.find()) {
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const HardwareScreen()));
      return;
    }
    setState(() {
      _busy = true;
      _log.clear();
      _phase = 'Connecting';
      _progress = null;
    });
    // goes on with the app in the background and the screen off; a notification tells the end
    await NativeBridge.keepAlive(true, title: 'Tama', text: 'Changing the game on the toy');
    unawaited(NativeBridge.askToNotify());
    try {
      final dev = await _connect();
      final d = sf.ParadiseSaveDevice(dev);
      // 1: which ROM is on the toy
      final cur = await _find(await _printOfToy(dev));
      _onToy = cur?.id;
      _say('On the toy: ${cur?.name ?? 'a ROM that is not in your library (Paradise ${dev.info!.name})'}.');
      // 2: its save, kept under that ROM
      try {
        final bk = await sf.devSaveRead(d, progress: _prog);
        final b = await _store.add(bk.file, title: 'Quick switch', source: cur?.name ?? 'My toy (${d.name})', edition: d.edition);
        if (cur != null) await app.prefs.setString('qs_save_${cur.id}', b.id);
        _say('Its save is kept${cur != null ? ' for ${cur.name}' : ' under Backups'}.');
      } catch (e) {
        _say('Its save could not be read ($e): nothing kept from this one.');
      }
      if (cur?.id == next.id) {
        _say('The toy already holds ${next.name}.');
      } else {
        // 3: the next ROM. Only a ROM made for this toy: another board's firmware (My Lab) starts
        // on it with a dark screen and no way back short of a chip programmer
        final plain = await lib.bytes(next);
        final port = paraLabPort(plain);
        if (madeForTheToy(plain)) {
          _say('${next.name} is this app\'s own try at My Lab for the toy. It never ran on a real toy and lacks changes the port that does run needs: not written. Use a My Lab port exported from ParaLab instead.');
          return;
        }
        if (edition(plain) == null && !port) {
          _say('${next.name} is not a ROM for the Paradise toy (it is made for another board). It is not written: the toy would stay dark.');
          return;
        }
        // ParaLab's My Lab port goes on as it is: its own start, flash tool and way back
        final img = port ? plain : await _withKeys(next, plain);
        dev.cancelRequested = false;
        final r = await dev.write(img, onlyChanged: true, keepSaves: false, rescueApp: port ? null : _flashApp, progress: _prog);
        _say('${next.name} written (${r.written} sectors).');
        await dev.hello();
        _onToy = next.id;
      }
      // 4: the save last had with it, and the clock
      final kept = _kept[next.id] ?? (await _store.list()).where((x) => x.id == app.prefs.getString('qs_save_${next.id}')).firstOrNull;
      var clock = false;
      if (kept != null && cur?.id != next.id) {
        try {
          final save = paraDecode(await kept.file.readAsBytes());
          final check = sf.devSaveCheck(save, d.edition, d.name);
          if (check.error != null) {
            _say('The save kept for ${next.name} does not fit: ${check.error}.');
          } else {
            final w = await sf.devSaveWrite(d, save, check.chk, guard: _flashApp, progress: _prog);
            clock = w.clock;
            _say('Your save for ${next.name} is back on it.');
          }
        } catch (e) {
          _say('The save kept for ${next.name} could not be written: $e');
        }
      } else if (kept == null && cur?.id != next.id) {
        _say('No save kept for ${next.name} yet: it starts as the ROM is.');
      }
      if (!clock) {
        final err = await sf.devClockNow(dev);
        _say(err == null ? 'Clock set from the phone.' : 'Clock: $err');
      } else {
        _say('Clock set.');
      }
      // 5: back to the game
      final ok = await dev.restart();
      await FastLink.reset(app.serial);
      _say(ok ? 'Done: the toy goes back to its game.' : 'Done. Press the toy\'s reset button to start the game.');
      if (ok) {
        _link?.dispose();
        _link = null;
        _dev = null;
      }
    } catch (e) {
      _say('Stopped: ${e is FlashError ? e.message : e}');
    } finally {
      unawaited(NativeBridge.notify('Quick switch', _log.isEmpty ? 'Finished.' : _log.last));
      if (!(app.backgroundRun && (app.games.isNotEmpty || app.machine != null))) await NativeBridge.keepAlive(false);
      await _loadKept();
      if (mounted) {
        setState(() {
          _busy = false;
          _phase = '';
          _progress = null;
        });
      }
    }
  }

  String _date(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final t = app.serial.transport;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Quick switch'),
        bottom: _busy ? PreferredSize(preferredSize: const Size.fromHeight(3), child: LinearProgressIndicator(value: _progress)) : null,
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 24), children: [
        Card(
          child: ListTile(
            leading: Icon(t != null ? Icons.usb : Icons.usb_off, color: t != null ? Colors.greenAccent : Colors.white38),
            title: Text(t == null ? (ICom.instance.looking ? 'Looking for the adapter …' : 'No adapter connected') : 'Adapter: ${t.label}'),
            subtitle: Text(t == null
                ? ICom.instance.note.isNotEmpty
                    ? '${ICom.instance.note}\nIt is looked for by itself: its cable first, then Bluetooth. Tap to choose by hand.'
                    : (UsbTransport.supported && _usb.isEmpty ? 'No USB adapter seen on this phone. Plug it in (OTG), or tap for Bluetooth and Wi-Fi.' : 'Tap to connect it.')
                : 'Put the toy on its download screen (or leave it on the flash screen if it is there), then tap a game.'),
            onTap: t == null ? () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const HardwareScreen())) : null,
          ),
        ),
        if (t == null)
          for (final a in _usb)
            Card(
              child: ListTile(
                leading: const Icon(Icons.cable),
                title: Text('USB: ${a.name}'),
                subtitle: const Text('Tap to open it (Android asks for the permission once).'),
                trailing: const Icon(Icons.link),
                onTap: () => _openUsb(a),
              ),
            ),
        if (t == null && _usbNote != null)
          Padding(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4), child: Text(_usbNote!, style: const TextStyle(color: Colors.orangeAccent))),
        if (_busy || _log.isNotEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (_busy) Text('$_phase${_progress != null ? '  ${(_progress! * 100).round()} %' : ' …'}', style: const TextStyle(fontWeight: FontWeight.w700)),
                for (final l in _log) Padding(padding: const EdgeInsets.only(top: 4), child: Text(l, style: const TextStyle(color: Colors.white70))),
              ]),
            ),
          ),
        const Padding(padding: EdgeInsets.fromLTRB(4, 12, 4, 4), child: Text('Tap the game the toy should hold')),
        for (final r in _roms)
          Card(
            child: ListTile(
              leading: Icon(_onToy == r.id ? Icons.egg_rounded : Icons.swap_horiz, color: _onToy == r.id ? Colors.greenAccent : null),
              title: Text(r.name),
              subtitle: Text(_onToy == r.id
                  ? 'On the toy now'
                  : _kept[r.id] != null
                      ? 'Your save of ${_date(_kept[r.id]!.date)} goes back with it'
                      : 'No save kept yet: starts as the ROM is'),
              enabled: !_busy,
              onTap: () => _switch(r),
            ),
          ),
        SwitchListTile(
          title: const Text('B and C into the flash screen'),
          subtitle: const Text('Every ROM written from here gets it: hold B and C while the toy starts (reset, or waking it) and it comes up ready to be written. If a toy comes up in the flash screen at every start instead, write the game again with this off and tell me.'),
          value: _emergency,
          onChanged: _busy
              ? null
              : (v) {
                  setState(() => _emergency = v);
                  app.prefs.setBool('qs_emergency3', v);
                },
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(4, 8, 4, 0),
          child: Text(
            'What happens: the app sees which ROM the toy holds, keeps its save under that ROM, writes the game you tapped, '
            'puts back the save you last had with that game, sets the clock and sends the toy back to its game.',
            style: TextStyle(fontSize: 12, color: Colors.white54),
          ),
        ),
      ]),
    );
  }
}
