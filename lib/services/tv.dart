import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../emu/rom_info.dart';
import '../paramix/save_flow.dart' as sf;
import '../paramix/saves.dart';
import 'app_state.dart';
import 'rom_library.dart';
import 'save_backups.dart';

/// The Apple TV link. The TV runs the same Paradise core on the games of this phone, and a Tama
/// is in one place at a time: the phone lends it (stops it, hands over the ROM, the key and the
/// save), the TV sends its save back whenever the game writes one, and returns the Tama when the
/// TV app is left.
///
/// What keeps a Tama from getting lost ([TvHandover]):
/// - A stay on the TV has a lease, a random name. Only saves under the current lease go into the
///   game, only complete ones, and only in order: an older one never replaces a newer one.
/// - The save is written next to the old one, read back, and only then put in its place and
///   confirmed. The TV keeps its own copy until that confirmation.
/// - The save as it was before the stay is kept as well (paradise-ID.before-tv.save).
/// - When the TV cannot be reached the game can still be opened here, from the last save that
///   arrived. Whatever the TV still had goes to Backups when it shows up again.

/// The app, as the hand-over sees it.
abstract class TvHost {
  /// The games started on this phone (they have a save).
  List<({String id, String name, bool last})> games();
  bool running(String id);
  bool shown(String id);

  /// Saves the game and stops it here.
  Future<void> stop(String id);

  /// The game is here again. [run]: it was living here when it left and goes on doing so;
  /// [show]: it was on the screen.
  Future<void> back(String id, {required bool run, required bool show});

  File save(String id);

  /// The ROM, its key and the care kept up by itself.
  Future<({File dump, int key, int care})> rom(String id);

  /// Keeps a save that has no place in the game any more.
  Future<void> keep(String id, Uint8List save);

  String? readLeases();
  Future<void> writeLeases(String json);

  /// Looks for the TV now.
  void look();
}

class _Lease {
  _Lease(this.lease, {required this.was, required this.shown}) : n = 0;
  _Lease.fromJson(Map<String, dynamic> m) : lease = m['lease'] as String, was = m['was'] == true, shown = m['shown'] == true, n = (m['n'] as num?)?.toInt() ?? 0;
  final String lease;

  /// The game was running here (on the screen: [shown]) when it left.
  final bool was, shown;

  /// The last save that arrived under this lease.
  int n;

  Map<String, dynamic> toJson() => {'lease': lease, 'was': was, 'shown': shown, 'n': n};
}

class TvHandover {
  TvHandover(this.host, this.send, {this.answerWithin = const Duration(seconds: 8), this.findWithin = const Duration(seconds: 5)}) {
    try {
      final m = jsonDecode(host.readLeases() ?? '{}') as Map<String, dynamic>;
      for (final e in ((m['out'] as Map<String, dynamic>?) ?? const {}).entries) {
        _out[e.key] = _Lease.fromJson(e.value as Map<String, dynamic>);
      }
      for (final e in ((m['done'] as Map<String, dynamic>?) ?? const {}).entries) {
        _done[e.key] = (e.value as num).toInt();
      }
    } catch (e) {
      debugPrint('tv leases: $e');
    }
  }

  final TvHost host;
  final Future<bool> Function(Map<String, dynamic> head, {String? file, Uint8List? body}) send;
  final Duration answerWithin, findWithin;

  /// The games on the TV now.
  final Map<String, _Lease> _out = {};

  /// Leases that are over, with the last save dealt with under each.
  final Map<String, int> _done = {};

  bool _up = false, _met = false; // connected; the TV said what it holds
  Completer<void>? _meeting;
  final Map<String, Completer<void>> _wanted = {};
  final Set<String> _warned = {};

  bool lent(String id) => _out.containsKey(id);
  bool get any => _out.isNotEmpty;

  Future<void> _store() {
    while (_done.length > 40) {
      _done.remove(_done.keys.first);
    }
    return host.writeLeases(jsonEncode({'out': {for (final e in _out.entries) e.key: e.value.toJson()}, 'done': _done}));
  }

  // one thing after the other, in the order it arrived
  Future<void> _line = Future.value();
  Future<void> _queue(Future<void> Function() f) => _line = _line.then((_) => f()).catchError((Object e, StackTrace s) => debugPrint('tv: $e\n$s'));

  Future<void> connected() => _queue(() async {
        _up = true;
        _met = false;
        await announce();
      });

  Future<void> disconnected() async {
    _up = _met = false;
  }

  /// Tells the TV which games there are.
  Future<void> announce() async {
    if (!_up) return;
    await send({
      't': 'games',
      'games': [for (final g in host.games()) {'id': g.id, 'name': g.name, 'last': g.last}],
    });
  }

  Future<void> message(Map<String, dynamic> m, Uint8List? body) => _queue(() async {
        switch (m['t']) {
          case 'holds':
            await _holds((m['holds'] as List?) ?? const []);
          case 'take':
            await _take(m['id'] as String, m['rev'] as String?);
          case 'dump':
            await _dump(m['id'] as String);
          case 'save':
            await _saved(m['id'] as String, m['lease'] as String, (m['n'] as num).toInt(), m['final'] == true, body);
        }
      });

  /// First thing on a connection: what the TV has. What it does not have any more (it never got
  /// it, or its app was deleted) is here; what it has under an old lease is asked back.
  Future<void> _holds(List<dynamic> list) async {
    final held = {for (final h in list) (h as Map)['id'] as String: h['lease'] as String};
    for (final id in _out.keys.toList()) {
      if (held[id] != _out[id]!.lease) await _home(id);
    }
    for (final h in held.entries) {
      if (_out[h.key]?.lease != h.value) await send({'t': 'recall', 'id': h.key, 'lease': h.value});
    }
    _met = true;
    _warned.clear();
    _meeting?.complete();
    _meeting = null;
  }

  /// The game is this phone's again, on the save it has.
  Future<void> _home(String id) async {
    final l = _out.remove(id);
    if (l == null) return;
    _done[l.lease] = l.n;
    await _store();
    final w = _wanted.remove(id);
    if (w != null) {
      w.complete(); // whoever asked for it goes on with it
    } else {
      await host.back(id, run: l.was, show: l.shown);
    }
  }

  Future<void> _dump(String id) async {
    final r = await host.rom(id);
    await send({'t': 'dump', 'id': id, 'rev': _rev(r.dump)}, file: r.dump.path);
  }

  static String _rev(File f) {
    final s = f.statSync();
    return '${s.size}-${s.modified.millisecondsSinceEpoch ~/ 1000}';
  }

  Future<void> _take(String id, String? have) async {
    final g = host.games().where((g) => g.id == id).firstOrNull;
    if (g == null) {
      await send({'t': 'refuse', 'id': id, 'why': 'Start this game on your iPhone first.'});
      return;
    }
    if (_wanted.containsKey(id)) {
      await send({'t': 'refuse', 'id': id, 'why': 'It is being opened on your iPhone.'});
      return;
    }
    final before = _out[id];
    final l = _Lease(_name(), was: before?.was ?? host.running(id), shown: before?.shown ?? host.shown(id));
    // the lease first: while the game stops here nothing starts it again
    _out[id] = l;
    await _store();
    await host.stop(id);
    var sent = false;
    try {
      final f = host.save(id);
      final save = await f.readAsBytes();
      if (!wholeSave(save)) throw 'the save is not complete';
      await _write(File(f.path.replaceFirst(RegExp(r'\.save$'), '.before-tv.save')), save);
      final r = await host.rom(id);
      final rev = _rev(r.dump);
      sent = rev == have || await send({'t': 'dump', 'id': id, 'rev': rev}, file: r.dump.path);
      sent = sent && await send({'t': 'give', 'id': id, 'name': g.name, 'lease': l.lease, 'key': r.key, 'care': r.care, 'rev': rev}, body: save);
    } catch (e) {
      debugPrint('tv take $id: $e');
      await send({'t': 'refuse', 'id': id, 'why': 'This game could not be sent: $e'});
    }
    if (!sent && _out[id] == l) await _home(id);
  }

  Future<void> _saved(String id, String lease, int n, bool last, Uint8List? body) async {
    // not confirmed, so the TV keeps its own
    if (body == null || !wholeSave(body)) return;
    final l = _out[id];
    if (l != null && l.lease == lease) {
      if (n > l.n) {
        await _write(host.save(id), body);
        l.n = n;
        await _store();
      }
      await send({'t': 'saved', 'id': id, 'lease': lease, 'n': n, 'final': last});
      if (last) await _home(id);
      return;
    }
    // from a stay that is over: the game went on here without it, so its last save is kept
    // beside it (the TV was told it is over and stops with that one)
    if (!last) return;
    if (n > (_done[lease] ?? 0)) {
      await host.keep(id, body);
      _done[lease] = n;
      await _store();
    }
    await send({'t': 'saved', 'id': id, 'lease': lease, 'n': n, 'final': true});
  }

  /// Before the game is used on this phone. Null: it is here. Else why not; asked a second time,
  /// the game goes on here from the last save that arrived.
  Future<String?> bringHome(String id) async {
    if (!lent(id)) return null;
    final w = _wanted.putIfAbsent(id, Completer<void>.new);
    try {
      if (!_met) {
        host.look();
        await (_meeting ??= Completer<void>()).future.timeout(findWithin, onTimeout: () {});
      }
      final l = _out[id];
      if (l == null) return null;
      if (_up) {
        await send({'t': 'recall', 'id': id, 'lease': l.lease});
        await w.future.timeout(answerWithin, onTimeout: () {});
      }
      final still = _out[id];
      if (still == null) return null;
      if (_warned.remove(id)) {
        await _queue(() async {
          // the last confirmed save is the game's from here on
          if (_out[id] == null) return;
          _done[still.lease] = still.n;
          _out.remove(id);
          await _store();
        });
        return null;
      }
      _warned.add(id);
      return 'This Tama is on your Apple TV, which does not answer. Open Tama on the Apple TV, then this game again, and it comes back as it is there.\n\n'
          'Open it once more without the TV and it goes on here from ${_when(host.save(id))}.';
    } finally {
      _wanted.remove(id);
    }
  }

  static String _when(File f) {
    if (!f.existsSync()) return 'its last save';
    final t = f.lastModifiedSync(), now = DateTime.now();
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final clock = '$h:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}';
    final today = t.year == now.year && t.month == now.month && t.day == now.day;
    return today ? 'its save of $clock' : 'its save of ${t.month}/${t.day}, $clock';
  }

  static final Random _random = Random.secure();
  static String _name() => [for (var i = 0; i < 8; i++) _random.nextInt(256).toRadixString(16).padLeft(2, '0')].join();

  /// Writes beside the file, reads it back, and only then takes the old one's place.
  static Future<void> _write(File to, Uint8List b) async {
    await to.parent.create(recursive: true);
    final tmp = File('${to.path}.part');
    await tmp.writeAsBytes(b, flush: true);
    if (!listEquals(await tmp.readAsBytes(), b)) throw FileSystemException('the save was not written whole', tmp.path);
    await tmp.rename(to.path);
  }

  /// A complete Paradise save: header, registers and every page to the last byte.
  static bool wholeSave(Uint8List b) {
    if (b.length < 40 || String.fromCharCodes(b, 0, 8) != 'TAMASAVE') return false;
    final d = ByteData.sublistView(b);
    int word(int i) => d.getUint32(i, Endian.little);
    if (word(8) != 3) return false;
    var i = 36 + word(32) * 8;
    if (i + 4 > b.length) return false;
    final pages = word(i);
    i += 4;
    if (pages == 0) return false;
    for (var p = 0; p < pages; p++) {
      if (i + 8 > b.length) return false;
      i += 8 + word(i + 4);
      if (i > b.length) return false;
    }
    return i == b.length;
  }
}

/// The hand-over, wired to the app and to ios/Runner/TvBridge.swift.
class TvLink implements TvHost {
  TvLink._();
  static final TvLink instance = TvLink._();
  static const _ch = MethodChannel('tama/tv');

  AppState get _app => AppState.instance;
  TvHandover? _h;

  bool lent(String id) => _h?.lent(id) ?? false;
  bool get any => _h?.any ?? false;

  /// Null when the game is here (see [TvHandover.bringHome]).
  Future<String?> bringHome(String id) async => _h?.bringHome(id);
  void announce() => unawaited(_h?.announce());

  /// Which games are on the TV, before any game is started here.
  void load() {
    if (Platform.isIOS) _h ??= TvHandover(this, _send);
  }

  /// From here on the TV is looked for (once its code was read).
  Future<void> start() async {
    final h = _h;
    if (h == null) return;
    _ch.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'up':
          await h.connected();
        case 'down':
          await h.disconnected();
        case 'message':
          final a = call.arguments as Map;
          await h.message(jsonDecode(a['head'] as String) as Map<String, dynamic>, a['body'] as Uint8List?);
      }
      return null;
    });
    try {
      await _ch.invokeMethod('start');
    } catch (e) {
      debugPrint('tv start: $e');
    }
  }

  Future<bool> _send(Map<String, dynamic> head, {String? file, Uint8List? body}) async {
    try {
      return await _ch.invokeMethod<bool>('send', {'head': jsonEncode(head), 'file': ?file, 'body': ?body}) ?? false;
    } catch (e) {
      debugPrint('tv send: $e');
      return false;
    }
  }

  RomEntry? _entry(String id) => _app.library.entries.where((e) => e.id == id && e.kind == RomKind.paradise).firstOrNull;

  @override
  List<({String id, String name, bool last})> games() => [
        for (final e in _app.library.entries.where((e) => e.kind == RomKind.paradise))
          if (save(e.id).existsSync() && save(e.id).lengthSync() > 0) (id: e.id, name: e.name, last: _app.prefs.getString('lastToy') == e.id),
      ];

  @override
  bool running(String id) => _app.games.containsKey(id);
  @override
  bool shown(String id) => _app.focused == id;

  @override
  Future<void> stop(String id) async {
    // the partner of a linked pair plays on the same kind of save: the link ends with the game
    if (_app.partnerRom?.id == id) await _app.unlink();
    await _app.stopGame(id);
    // the phone has to hear the TV give it back, also with the app in the background
    if (_app.backgroundRun) await _app.keepAwake();
  }

  @override
  Future<void> back(String id, {required bool run, required bool show}) async {
    final e = _entry(id);
    if (run && e != null && !running(id)) await _app.playParadise(e, focus: show && _app.focused == null && _app.machine == null);
    await _app.maySleep();
  }

  @override
  File save(String id) => File('${_app.library.saveDir.path}/paradise-$id.save');

  @override
  Future<({File dump, int key, int care})> rom(String id) async {
    final e = _entry(id);
    if (e == null) throw 'this game is not on the iPhone any more';
    return (dump: await _app.library.romFile(e), key: _app.paradiseKey(e) ?? kParadiseKey, care: _app.autoCare(e));
  }

  @override
  Future<void> keep(String id, Uint8List save) => keepSave(id, save, 'From the Apple TV');

  /// Under Backups, as a whole save (with its ROM a game's save says which Paradise it is).
  Future<void> keepSave(String id, Uint8List save, String title) async {
    final e = _entry(id);
    final store = SaveBackups(Directory('${_app.library.docs.path}/save_backups'));
    final source = 'the game ${e?.name ?? id}';
    try {
      final s = sf.gameSave(await _app.library.bytes(e!), save);
      await store.add(paraWrite(s, s.edition), title: title, source: source, edition: s.edition);
    } catch (err) {
      debugPrint('tv keep: $err');
      await store.add(save, title: title, source: source, edition: 0);
    }
  }

  @override
  String? readLeases() => _app.prefs.getString('tvLeases');
  @override
  Future<void> writeLeases(String json) => _app.prefs.setString('tvLeases', json);
  @override
  void look() => unawaited(_ch.invokeMethod('look').then((_) {}, onError: (Object e) => debugPrint('tv look: $e')));
}
