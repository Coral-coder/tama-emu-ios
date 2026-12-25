// The hand-over of a Tama between the iPhone and the Apple TV: the phone's side against a TV
// played by the test, with the things that go wrong (power, network, closed apps, cleared storage).
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tama_tools/services/tv.dart';

/// A complete save that tells which one it is by its last byte.
Uint8List saveOf(int v) {
  final b = BytesBuilder();
  void word(int x) => b.add([x & 255, x >> 8 & 255, x >> 16 & 255, x >> 24 & 255]);
  b.add('TAMASAVE'.codeUnits);
  word(3);
  word(1000 + v); // time, low and high
  word(0);
  word(7);
  word(6);
  word(1);
  word(1); // one register
  word(0x304);
  word(7);
  word(1); // one page
  word(0xEFE);
  word(4);
  b.add([1, 2, 3, v]);
  return b.toBytes();
}

int which(Uint8List b) => b.last;

class Host implements TvHost {
  Host(this.dir) {
    dump.writeAsBytesSync(List.filled(64, 9));
  }
  final Directory dir;
  File get dump => File('${dir.path}/dump.bin');
  final Set<String> alive = {};
  String? onScreen;
  final List<(String, int)> kept = [];
  final List<String> resumed = [];
  String? leases;
  int looked = 0;
  void Function()? onLook;

  @override
  List<({String id, String name, bool last})> games() => [
        for (final id in ['neon', 'land'])
          if (save(id).existsSync()) (id: id, name: id, last: id == 'neon'),
      ];
  @override
  bool running(String id) => alive.contains(id);
  @override
  bool shown(String id) => onScreen == id;
  @override
  Future<void> stop(String id) async {
    alive.remove(id);
    if (onScreen == id) onScreen = null;
  }

  @override
  Future<void> back(String id, {required bool run, required bool show}) async {
    if (!run) return;
    alive.add(id);
    if (show) onScreen = id;
    resumed.add(id);
  }

  @override
  File save(String id) => File('${dir.path}/paradise-$id.save');
  @override
  Future<({File dump, int key, int care})> rom(String id) async => (dump: dump, key: 0x5AAF34FB, care: 3);
  @override
  Future<void> keep(String id, Uint8List s) async => kept.add((id, which(s)));
  @override
  String? readLeases() => leases;
  @override
  Future<void> writeLeases(String json) async => leases = json;
  @override
  void look() {
    looked++;
    onLook?.call();
  }

  int now(String id) => which(save(id).readAsBytesSync());
}

void main() {
  late Directory dir;
  late Host host;
  late List<(Map<String, dynamic>, Uint8List?)> said;
  var works = true;
  late TvHandover h;

  TvHandover make() => TvHandover(host, (head, {file, body}) async {
        if (!works) return false;
        said.add((head, body));
        return true;
      }, answerWithin: const Duration(milliseconds: 60), findWithin: const Duration(milliseconds: 40));

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('tv');
    host = Host(dir);
    host.save('neon').writeAsBytesSync(saveOf(1));
    host.alive.add('neon');
    host.onScreen = 'neon';
    said = [];
    works = true;
    h = make();
  });
  tearDown(() => dir.delete(recursive: true));

  List<String> types() => [for (final s in said) s.$1['t'] as String];
  Map<String, dynamic> lastOf(String t) => said.lastWhere((s) => s.$1['t'] == t).$1;

  Future<String> lend({String? rev}) async {
    await h.connected();
    await h.message({'t': 'holds', 'holds': []}, null);
    await h.message({'t': 'take', 'id': 'neon', 'rev': rev}, null);
    return lastOf('give')['lease'] as String;
  }

  Future<void> saved(String lease, int n, int v, {bool last = false}) =>
      h.message({'t': 'save', 'id': 'neon', 'lease': lease, 'n': n, 'final': last}, saveOf(v));

  test('to the TV and back', () async {
    final lease = await lend();
    expect(types(), ['games', 'dump', 'give']);
    expect(host.alive, isEmpty, reason: 'it never runs in two places');
    expect(h.lent('neon'), isTrue);
    expect(which(said.last.$2!), 1);
    await saved(lease, 1, 2);
    expect(host.now('neon'), 2);
    expect(host.alive, isEmpty);
    await saved(lease, 2, 3, last: true);
    expect(host.now('neon'), 3);
    expect(lastOf('saved')['final'], true);
    expect(h.lent('neon'), isFalse);
    expect(host.alive, {'neon'});
    expect(host.onScreen, 'neon', reason: 'back on the screen it left');
    expect(which(File('${dir.path}/paradise-neon.before-tv.save').readAsBytesSync()), 1);
  });

  test('the ROM is only sent when the TV does not have it', () async {
    await lend();
    final rev = lastOf('dump')['rev'] as String;
    said.clear();
    h = make();
    host.leases = null;
    h = make();
    await lend(rev: rev);
    expect(types(), ['games', 'give']);
  });

  test('a game that was not running here is not started when it comes back', () async {
    host.alive.clear();
    host.onScreen = null;
    final lease = await lend();
    await saved(lease, 1, 2, last: true);
    expect(host.now('neon'), 2);
    expect(host.alive, isEmpty);
    expect(host.onScreen, isNull);
  });

  test('a broken save is neither stored nor confirmed', () async {
    final lease = await lend();
    final b = saveOf(9);
    said.clear();
    await h.message({'t': 'save', 'id': 'neon', 'lease': lease, 'n': 1, 'final': true}, Uint8List.sublistView(b, 0, b.length - 3));
    await h.message({'t': 'save', 'id': 'neon', 'lease': lease, 'n': 2, 'final': true}, null);
    expect(host.now('neon'), 1);
    expect(said, isEmpty);
    expect(h.lent('neon'), isTrue);
  });

  test('an older save never replaces a newer one', () async {
    final lease = await lend();
    await saved(lease, 5, 5);
    await saved(lease, 4, 4);
    expect(host.now('neon'), 5);
  });

  test('the TV loses power: opened here again it says so, then goes on from the last save', () async {
    final lease = await lend();
    await saved(lease, 1, 2);
    await h.disconnected();
    final why = await h.bringHome('neon');
    expect(why, contains('Apple TV'));
    expect(host.looked, 1);
    expect(h.lent('neon'), isTrue);
    expect(await h.bringHome('neon'), isNull);
    expect(h.lent('neon'), isFalse);
    expect(host.now('neon'), 2);
    // the TV comes back with what it still had: kept beside the game, once
    await h.connected();
    await h.message({'t': 'holds', 'holds': [{'id': 'neon', 'lease': lease}]}, null);
    expect(lastOf('recall')['lease'], lease);
    await saved(lease, 6, 6);
    await saved(lease, 7, 7, last: true);
    await saved(lease, 7, 7, last: true);
    expect(host.now('neon'), 2);
    expect(host.kept, [('neon', 7)]);
    expect(lastOf('saved')['final'], true);
  });

  test('the TV loses power and comes back: the stay goes on', () async {
    final lease = await lend();
    await h.disconnected();
    said.clear();
    await h.connected();
    await h.message({'t': 'holds', 'holds': [{'id': 'neon', 'lease': lease}]}, null);
    expect(types(), ['games']);
    expect(host.alive, isEmpty);
    await saved(lease, 3, 6, last: true);
    expect(host.now('neon'), 6);
  });

  test('the TV\'s storage was cleared: the Tama is here again from the last save', () async {
    final lease = await lend();
    await saved(lease, 1, 2);
    await h.disconnected();
    await h.connected();
    await h.message({'t': 'holds', 'holds': []}, null);
    expect(h.lent('neon'), isFalse);
    expect(host.alive, {'neon'});
    expect(host.now('neon'), 2);
  });

  test('the phone app was closed in between: the lease is remembered', () async {
    final lease = await lend();
    await saved(lease, 1, 2);
    h = make();
    expect(h.lent('neon'), isTrue);
    await h.connected();
    await h.message({'t': 'holds', 'holds': [{'id': 'neon', 'lease': lease}]}, null);
    await saved(lease, 1, 9); // already here
    expect(host.now('neon'), 2);
    await saved(lease, 2, 3, last: true);
    expect(host.now('neon'), 3);
    // the confirmation got lost and the TV sends it once more
    await saved(lease, 2, 3, last: true);
    expect(host.kept, isEmpty);
    expect(lastOf('saved')['final'], true);
  });

  test('opened here while the TV plays it: it comes back at once, as it is there', () async {
    final lease = await lend();
    final back = h.bringHome('neon');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(lastOf('recall')['lease'], lease);
    host.resumed.clear();
    await saved(lease, 1, 8, last: true);
    expect(await back, isNull);
    expect(host.now('neon'), 8);
    expect(host.resumed, isEmpty, reason: 'whoever asked for it starts it');
  });

  test('opened here while the TV is just being found', () async {
    final lease = await lend();
    await h.disconnected();
    host.onLook = () async {
      await h.connected();
      await h.message({'t': 'holds', 'holds': [{'id': 'neon', 'lease': lease}]}, null);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await saved(lease, 4, 4, last: true);
    };
    expect(await h.bringHome('neon'), isNull);
    expect(host.now('neon'), 4);
  });

  test('the connection breaks while it is handed over: it stays here', () async {
    await h.connected();
    await h.message({'t': 'holds', 'holds': []}, null);
    works = false;
    await h.message({'t': 'take', 'id': 'neon', 'rev': null}, null);
    expect(h.lent('neon'), isFalse);
    expect(host.alive, {'neon'});
    expect(host.now('neon'), 1);
  });

  test('the TV never got it: it is here again on the next connection', () async {
    await lend();
    await h.disconnected();
    await h.connected();
    await h.message({'t': 'holds', 'holds': []}, null);
    expect(h.lent('neon'), isFalse);
    expect(host.alive, {'neon'});
  });

  test('a game never started here, or with a damaged save, is not lent', () async {
    await h.connected();
    await h.message({'t': 'holds', 'holds': []}, null);
    await h.message({'t': 'take', 'id': 'land', 'rev': null}, null);
    expect(types().last, 'refuse');
    host.save('neon').writeAsBytesSync([1, 2, 3]);
    await h.message({'t': 'take', 'id': 'neon', 'rev': null}, null);
    expect(types().last, 'refuse');
    expect(h.lent('neon'), isFalse);
    expect(host.alive, {'neon'});
  });

  test('the storage is full: not confirmed, the old save stays', () async {
    final lease = await lend();
    said.clear();
    Directory('${host.save('neon').path}.part').createSync();
    await saved(lease, 1, 2, last: true);
    expect(host.now('neon'), 1);
    expect(types(), isNot(contains('saved')));
    expect(h.lent('neon'), isTrue);
  });
}
