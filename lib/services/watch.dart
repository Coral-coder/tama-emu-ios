import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../emu/rom_info.dart';
import 'app_state.dart';
import 'cloud.dart';
import 'rom_library.dart';

/// The Apple Watch link: the ROMs go to the watch. The Tama itself is one and the same everywhere
/// ([CloudLink]).
class WatchLink {
  WatchLink._();
  static final WatchLink instance = WatchLink._();
  static const _ch = MethodChannel('tama/watch');

  bool get available => Platform.isIOS;

  void start() {
    if (!available) return;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'save') await _received(Map<String, dynamic>.from(call.arguments as Map));
      if (call.method == 'want') await _wanted(call.arguments as String);
      return null;
    });
    _pending();
  }

  Future<void> _pending() async {
    try {
      final list = await _ch.invokeMethod<List<dynamic>>('pending') ?? [];
      for (final m in list) {
        await _received(Map<String, dynamic>.from(m as Map));
      }
    } catch (e) {
      debugPrint('watch pending: $e');
    }
  }

  /// A save as a file, from a first version of the watch app: it replaces the phone's (the game restarts on it when it is open here).
  Future<void> _received(Map<String, dynamic> m) async {
    final app = AppState.instance;
    final id = m['id'] as String?;
    final path = m['path'] as String?;
    if (id == null || path == null) return;
    final e = app.library.entries.where((x) => x.id == id);
    if (e.isEmpty) return;
    final f = File(path);
    if (!await f.exists()) return;
    // the Tama is being played on the Apple TV, whose saves go on here: the watch's is kept beside
    if (CloudLink.instance.lent(id)) {
      await CloudLink.instance.keepSave(id, await f.readAsBytes(), 'From the Apple Watch');
      await f.delete();
      return;
    }
    final dest = app.library.paradiseSave(e.first);
    // the newer save wins: the watch's when it was written after the phone's
    final watchAt = ((m['savedAt'] as num?)?.toDouble() ?? 0) * 1000;
    final phoneAt = await dest.exists() ? (await dest.lastModified()).millisecondsSinceEpoch.toDouble() : 0.0;
    if (watchAt > 0 && watchAt < phoneAt - 2000) {
      await f.delete();
      return;
    }
    final running = app.games.containsKey(id);
    final focused = app.focused == id;
    if (running) await app.stopGame(id);
    await dest.parent.create(recursive: true);
    await f.copy(dest.path);
    await f.delete();
    if (running) {
      await app.playParadise(e.first, focus: focused);
    } else {
      CloudLink.instance.told(id);
    }
  }

  /// The pet is calling: the watch pops up a notification with sound and a tap on the wrist.
  Future<void> call(String name, [String? why]) async {
    if (!available) return;
    try {
      await _ch.invokeMethod('call', {'name': name, 'why': why});
    } catch (e) {
      debugPrint('watch call: $e');
    }
  }

  /// The ROMs of the games you play go to the watch, each once, so opening Tama there simply goes
  /// on. Called when the app goes to the background.
  Future<String?> syncAll() async {
    if (!available) return 'Only on iPhone.';
    final app = AppState.instance;
    try {
      final st = Map<String, dynamic>.from(await _ch.invokeMethod('status') as Map);
      if (st['supported'] != true || st['paired'] != true) return 'No Apple Watch is paired with this iPhone.';
      if (st['installed'] != true) return 'Install Tama on your Apple Watch first (Watch app on the iPhone → Available apps).';
      final sent = (app.prefs.getStringList('watchSent') ?? const <String>[]).toSet();
      var n = 0;
      for (final e in app.library.entries.where((x) => x.kind == RomKind.paradise)) {
        final save = app.library.paradiseSave(e);
        if (!await save.exists() || await save.length() == 0) continue; // only games started here
        n++;
        final rev = await CloudLink.instance.romOf(e);
        if (!sent.contains('${e.id} $rev')) {
          await _send(e, rev);
          sent
            ..removeWhere((x) => x.split(' ').first == e.id)
            ..add('${e.id} $rev');
        }
      }
      await app.prefs.setStringList('watchSent', sent.toList());
      return n == 0 ? 'Play a game here first: the watch continues games started on the phone.' : null;
    } on PlatformException catch (err) {
      return err.message ?? '$err';
    } catch (err) {
      return '$err';
    }
  }

  /// The watch opened a game whose ROM it does not have (any more).
  Future<void> _wanted(String id) async {
    final e = AppState.instance.library.entries.where((x) => x.id == id && x.kind == RomKind.paradise).firstOrNull;
    if (e == null) return;
    try {
      await _send(e, await CloudLink.instance.romOf(e));
    } catch (err) {
      debugPrint('watch rom: $err');
    }
  }

  Future<void> _send(RomEntry e, String rev) async =>
      _ch.invokeMethod('send', {'id': e.id, 'rev': rev, 'dump': (await AppState.instance.library.romFile(e)).path});
}
