// What the iPhone does with its games when the one Tama changes hands (lib/services/cloud.dart). Who
// has a game and which save is the newest is said by the native side, played here by the test; its
// own rules are checked in ios/check.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tama_tools/services/cloud.dart';

/// iCloud and this iPhone's native side: who has a game, and calls in the order they came.
class Native {
  final Map<String, String> holder = {}; // game: device (none: nobody, or here)
  final Set<String> late = {};
  final List<String> calls = [];
  Completer<void>? wait;

  Future<Object?> call(String m, Map<String, Object?> a) async {
    final id = a['id'];
    if (m != 'status' && m != 'brings') calls.add('$m $id${a.containsKey('on') ? ' ${a['on']}' : ''}');
    switch (m) {
      case 'status':
        return {for (final e in holder.entries) if ((a['games'] as List).contains(e.key)) e.key: {'by': e.value, 'on': 2}};
      case 'open':
        await wait?.future;
        holder.remove(id);
        return {'keep': 5, 'nanny': true, 'careAt': 9.0};
      case 'brings':
        return late.remove(id);
    }
    return null;
  }
}

class App implements OneTamaApp {
  late OneTama one;
  final Map<String, bool> on = {}; // running: on the screen
  final Map<String, int> keep = {};
  @override
  bool inFront = true, livesOn = true;
  @override
  Iterable<String> get games => ['neon', 'land'];
  @override
  bool running(String id) => on.containsKey(id);
  @override
  String? get shown => on.entries.where((e) => e.value).map((e) => e.key).firstOrNull;
  @override
  Future<void> stop(String id) async {
    on.remove(id);
    await one.left(id);
  }

  @override
  Future<void> play(String id, {required bool show}) async {
    if (await one.open(id) != null) return;
    if (show) on.updateAll((k, v) => false);
    on[id] = show;
  }

  @override
  Map<String, Object?> facts(String id) => {'id': id};
  @override
  String path(String id) => '/$id';
  @override
  Future<void> cared(String id, {required int keep, required bool nanny, required double at}) async => this.keep[id] = keep;
}

(App, Native) world() {
  final a = App(), n = Native();
  a.one = OneTama(a, n.call);
  return (a, n);
}

void main() {
  test('opened on the TV: it stops here with its save sent, and lives on here when the TV leaves it', () async {
    final (a, n) = world();
    await a.play('neon', show: true);
    await a.play('land', show: false);
    expect(a.keep['neon'], 5, reason: 'the care chosen on another device');
    n.calls.clear();
    n.holder['neon'] = 'Apple TV';
    await a.one.changed();
    expect(a.on, {'land': false});
    expect(n.calls, ['saved neon', 'place neon 0']);
    expect(a.one.lent('neon') && a.one.any, true);
    expect(a.one.where('neon'), 'Apple TV');
    // nothing of it is started while the TV has it
    await a.one.changed();
    expect(a.on, {'land': false});
    // the app is not on screen when the TV leaves it
    a.inFront = false;
    n.holder.clear();
    n.calls.clear();
    await a.one.changed();
    expect(a.on, {'land': false, 'neon': true}, reason: 'back on the screen it was on');
    expect(n.calls, ['open neon 1']);
    expect(a.one.any, false);
  });

  test('the app is opened while the TV has the Tama: it goes on here', () async {
    final (a, n) = world();
    await a.play('neon', show: true);
    a.inFront = false;
    await a.one.behind();
    expect(n.calls.last, 'place neon 1');
    n.holder['neon'] = 'Apple TV';
    await a.one.changed();
    expect(a.on, isEmpty);
    a.inFront = true;
    await a.one.inFront();
    expect(a.on, {'neon': true});
    expect(n.holder, isEmpty);
    expect(n.calls.sublist(n.calls.length - 2), ['open neon 2', 'place neon 2']);
  });

  test('another game is on the screen by then: that one stays', () async {
    final (a, n) = world();
    await a.play('neon', show: true);
    n.holder['neon'] = 'Apple Watch';
    await a.one.changed();
    await a.play('land', show: true);
    await a.one.inFront();
    expect(a.on, {'land': true});
    n.holder.clear();
    await a.one.changed();
    expect(a.on, {'land': true, 'neon': false});
  });

  test('games that do not live on in the background are left when the app is, and not started there', () async {
    final (a, n) = world();
    a.livesOn = false;
    await a.play('neon', show: true);
    a.inFront = false;
    await a.one.behind();
    expect(n.calls.last, 'place neon 0');
    n.holder['neon'] = 'Apple TV';
    await a.one.changed();
    n.holder.clear();
    await a.one.changed();
    expect(a.on, isEmpty);
    a.inFront = true;
    await a.one.inFront();
    expect(a.on, {'neon': true}, reason: 'the app is back');
  });

  test('while a game is on its way here, news does not stop it', () async {
    final (a, n) = world();
    n.holder['neon'] = 'Apple TV';
    await a.one.load();
    expect(a.one.lent('neon'), true);
    n.wait = Completer();
    final p = a.play('neon', show: true);
    await a.one.changed();
    n.wait!.complete();
    await p;
    expect(a.on, {'neon': true});
    expect(a.one.lent('neon'), false);
    // a second opening asks nobody
    n.calls.clear();
    await a.play('neon', show: true);
    expect(n.calls, isEmpty);
  });

  test('the last save of the other device comes late: the game goes on from it', () async {
    final (a, n) = world();
    await a.play('neon', show: true);
    n.late.add('neon');
    n.calls.clear();
    await a.one.changed();
    expect(a.on, {'neon': true});
    expect(n.calls, ['saved neon', 'place neon 0', 'open neon 2']);
  });

  test('started in the background by iOS: the Tama stays where it is until the app is opened', () async {
    final (a, n) = world();
    n.holder['neon'] = 'Apple TV';
    a.inFront = false;
    await a.one.load();
    a.one.wants('neon');
    await a.one.changed();
    expect(a.on, isEmpty);
    a.inFront = true;
    await a.one.inFront();
    expect(a.on, {'neon': true});
  });
}
