import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../emu/rom_info.dart';
import '../paramix/save_flow.dart' as sf;
import '../paramix/saves.dart';
import 'app_state.dart';
import 'rom_library.dart';
import 'save_backups.dart';

/// One Tama on iPhone, Apple Watch and Apple TV, through the user's iCloud.
///
/// Which save is the newest and who has a game is worked out natively, the same on every device
/// (ios/Shared/CloudTama.swift). This is what the app does with it ([OneTama]): a game that is
/// opened here is brought to its newest save and is this phone's from then on; one that is opened
/// elsewhere stops here, with its last save sent, and lives on here when the other device leaves it.

/// The app, as [OneTama] sees it.
abstract class OneTamaApp {
  /// The Paradise games of this phone.
  Iterable<String> get games;
  bool running(String id);

  /// The game on the screen, if any (also a toy that is not a Paradise: then something else).
  String? get shown;
  bool get inFront;

  /// Games go on living here while the app is not on screen.
  bool get livesOn;

  /// Saves the game and stops it ([OneTama.left] is called on the way).
  Future<void> stop(String id);
  Future<void> play(String id, {required bool show});
  Map<String, Object?> facts(String id);
  String path(String id);
  Future<void> cared(String id, {required int keep, required bool nanny, required double at});
}

class OneTama {
  OneTama(this.app, this.call);
  final OneTamaApp app;
  final Future<Object?> Function(String method, Map<String, Object?> args) call;

  /// Games that another device has: its name.
  Map<String, String> _away = {};

  /// Games that were living here when another device opened them (on the screen: true).
  final Map<String, bool> _was = {};
  final Set<String> _opening = {};

  bool lent(String id) => _away.containsKey(id);
  String? where(String id) => _away[id];

  /// A game that lived here is on another device: the app stays up to go on with it afterwards.
  bool get any => _was.isNotEmpty;

  // one thing after the other
  Future<void> _line = Future.value();
  Future<void> _queue(Future<void> Function() f) => _line = _line.then((_) => f()).catchError((Object e, StackTrace s) => debugPrint('one tama: $e\n$s'));

  Future<Map<String, String>> _status() async {
    final m = await call('status', {'games': app.games.toList()}) as Map? ?? const {};
    return {for (final e in m.entries) e.key as String: (e.value as Map)['by'] as String};
  }

  Future<void> load() async => _away = await _status();

  /// It is on another device, and wanted here as soon as the app is on screen.
  void wants(String id) => _was[id] = true;

  /// Before the game is used here: it is this phone's, on its newest save. Null, or why not.
  Future<String?> open(String id) async {
    if (app.running(id) && !lent(id)) return null;
    _opening.add(id);
    try {
      final r = await call('open', {...app.facts(id), 'path': app.path(id), 'on': app.inFront ? 2 : 1}) as Map? ?? const {};
      if (r['careAt'] is num) await app.cared(id, keep: r['keep'] as int, nanny: r['nanny'] as bool, at: (r['careAt'] as num).toDouble());
      _away.remove(id);
      _was.remove(id);
      return null;
    } on PlatformException catch (e) {
      return e.message ?? '$e';
    } finally {
      _opening.remove(id);
    }
  }

  /// The game wrote its save; it was played for so many seconds since the last one.
  Future<void> saved(String id, double played) => call('saved', {...app.facts(id), 'path': app.path(id), 'played': played});

  /// The care was chosen anew.
  Future<void> told(String id) => call('tell', {...app.facts(id), 'path': app.path(id)});

  /// The save was thrown away by hand.
  Future<void> reset(String id) => call('reset', {'id': id});

  /// The game stopped here: its last save goes out, and it is free for the other devices.
  Future<void> left(String id) async {
    await saved(id, 0);
    await call('place', {'id': id, 'on': 0});
  }

  /// Something of another device came in.
  Future<void> changed() => _queue(() async {
        final st = await _status();
        for (final id in app.games.toList()) {
          if (!app.running(id) || _opening.contains(id)) continue;
          final shown = app.shown == id;
          if (st.containsKey(id)) {
            _was[id] = shown;
            _away = st;
            await app.stop(id);
          } else if (await call('brings', {'id': id, 'path': app.path(id)}) == true) {
            // the device it was on before sent its last save late
            await app.stop(id);
            await app.play(id, show: shown);
          }
        }
        _away = {for (final e in st.entries) if (!_opening.contains(e.key)) e.key: e.value};
        // left elsewhere: it lives on here
        for (final id in _was.keys.toList()) {
          if (_away.containsKey(id) || !(app.inFront || app.livesOn)) continue;
          final shown = _was.remove(id)!;
          await app.play(id, show: shown && app.shown == null);
        }
      });

  /// The app is on screen again: the game that was on it is wanted here now, wherever it is.
  Future<void> inFront() => _queue(() async {
        final id = _was.entries.where((e) => e.value).map((e) => e.key).firstOrNull;
        if (id != null && app.shown == null) await app.play(id, show: true);
        for (final g in app.games) {
          if (app.running(g)) await call('place', {'id': g, 'on': 2});
        }
      });

  /// The app went off the screen; the games live on, or rest until it is back.
  Future<void> behind() => _queue(() async {
        for (final g in app.games) {
          if (app.running(g)) await call('place', {'id': g, 'on': app.livesOn ? 1 : 0});
        }
      });
}

/// [OneTama], wired to the app and to ios/Runner/CloudBridge.swift and TvBridge.swift.
class CloudLink implements OneTamaApp {
  CloudLink._();
  static final CloudLink instance = CloudLink._();
  static const _ch = MethodChannel('tama/cloud'), _tv = MethodChannel('tama/tv');

  AppState get _app => AppState.instance;
  OneTama? _one;
  final Map<String, String> _rom = {};

  /// Whether the app was opened by its user (iOS also starts it in the background by itself).
  bool onScreen = true;

  bool lent(String id) => _one?.lent(id) ?? false;
  bool get any => (_one?.any ?? false) && _app.backgroundRun;
  void wants(String id) => _one?.wants(id);

  /// Null when the game is here (see [OneTama.open]).
  Future<String?> bringHome(String id) async {
    final e = _entry(id);
    if (_one == null || e == null || e.kind != RomKind.paradise) return null;
    await romOf(e);
    return _one!.open(id);
  }

  /// Who has what, before any game is started here.
  Future<void> load() async {
    if (!Platform.isIOS) return;
    final one = _one = OneTama(this, (m, a) => _ch.invokeMethod<Object?>(m, a));
    _ch.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'changed':
          await one.changed();
        case 'aside':
          final a = call.arguments as Map;
          await keepSave(a['id'] as String, a['save'] as Uint8List, 'From ${a['from'] == 'another device' ? 'another device' : 'the ${a['from']}'}');
      }
      return null;
    });
    // the Apple TV gets a game's ROM from here
    _tv.setMethodCallHandler((call) async {
      final e = call.method == 'rom' ? _entry(call.arguments as String) : null;
      if (e == null) return null;
      return {'path': (await _app.library.romFile(e)).path, 'rev': await romOf(e)};
    });
    try {
      onScreen = await _ch.invokeMethod<bool>('onScreen') ?? true;
      await one.load();
    } catch (e) {
      debugPrint('cloud load: $e');
    }
  }

  /// The games are up: what comes in from now on counts.
  Future<void> start() async {
    if (_one == null) return;
    try {
      await _ch.invokeMethod('start');
      await _tv.invokeMethod('start');
      // the others learn of the Tamas that are here (the first time, or changed while it was closed)
      for (final e in _app.library.entries.where((e) => e.kind == RomKind.paradise)) {
        final f = File(path(e.id));
        if (!await f.exists() || await f.length() == 0) continue;
        await romOf(e);
        if (!running(e.id)) await _one!.told(e.id);
      }
      await _one!.changed();
    } catch (e) {
      debugPrint('cloud start: $e');
    }
  }

  void saved(String id, double played) => unawaited(_one?.saved(id, played).catchError((Object e) => debugPrint('cloud saved: $e')));
  void told(String id) => unawaited(_one?.told(id).catchError((Object e) => debugPrint('cloud told: $e')));
  Future<void> left(String id) async => _one?.left(id).catchError((Object e) => debugPrint('cloud left: $e'));
  Future<void> reset(String id) async => _one?.reset(id);
  void onForeground() => unawaited(_one?.inFront());
  void onBackground() => unawaited(_one?.behind());

  RomEntry? _entry(String id) => _app.library.entries.where((e) => e.id == id && e.kind == RomKind.paradise).firstOrNull;

  /// Which ROM a save runs on: a print of its bytes, made once per file.
  Future<String> romOf(RomEntry e) async {
    final f = await _app.library.romFile(e);
    final s = await f.stat();
    final stamp = '${s.size}-${s.modified.millisecondsSinceEpoch}';
    final kept = _app.prefs.getString('rom_${e.id}')?.split(' ');
    if (kept != null && kept.length == 2 && kept[0] == stamp) return _rom[e.id] = kept[1];
    final p = await compute(_print, f.path);
    await _app.prefs.setString('rom_${e.id}', '$stamp $p');
    return _rom[e.id] = p;
  }

  static String _print(String path) => sha1.convert(File(path).readAsBytesSync()).toString().substring(0, 16);

  // ---- the app ----

  @override
  Iterable<String> get games => [for (final e in _app.library.entries) if (e.kind == RomKind.paradise) e.id];
  @override
  bool running(String id) => _app.games.containsKey(id) || _app.partnerId == id;
  @override
  String? get shown => _app.focused ?? (_app.machine == null ? null : '');
  @override
  bool get inFront => !_app.inBackground;
  @override
  bool get livesOn => _app.backgroundRun;

  @override
  Future<void> stop(String id) async {
    // the partner of a linked pair plays on the same kind of save: the link ends with the game
    if (_app.partnerId == id) await _app.unlink();
    await _app.stopGame(id);
    // it is taken up again here when the other device leaves it, also with the app in the background
    if (_app.backgroundRun) await _app.keepAwake();
  }

  @override
  Future<void> play(String id, {required bool show}) async {
    final e = _entry(id);
    if (e != null) await _app.playParadise(e, focus: show);
    await _app.maySleep();
  }

  @override
  Map<String, Object?> facts(String id) {
    final e = _entry(id)!;
    return {
      'id': id,
      'name': e.name.replaceFirst('Tamagotchi Paradise · ', ''),
      'key': _app.paradiseKey(e) ?? kParadiseKey,
      'keep': _app.autoCare(e),
      'nanny': _app.nanny(id),
      'careAt': _app.prefs.getDouble('careAt_$id') ?? 0.0,
      'rom': _rom[id] ?? _app.prefs.getString('rom_$id')?.split(' ').last ?? '',
    };
  }

  @override
  String path(String id) => '${_app.library.saveDir.path}/paradise-$id.save';

  @override
  Future<void> cared(String id, {required int keep, required bool nanny, required double at}) => _app.setCare(id, keep: keep, nanny: nanny, at: at);

  /// Under Backups, as a whole save (with its ROM a game's save says which Paradise it is).
  Future<void> keepSave(String id, Uint8List save, String title) async {
    final e = _entry(id);
    final store = SaveBackups(Directory('${_app.library.docs.path}/save_backups'));
    final source = 'the game ${e?.name ?? id}';
    try {
      final s = sf.gameSave(await _app.library.bytes(e!), save);
      await store.add(paraWrite(s, s.edition), title: title, source: source, edition: s.edition);
    } catch (err) {
      debugPrint('cloud keep: $err');
      await store.add(save, title: title, source: source, edition: 0);
    }
  }
}
