import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../emu/rom_info.dart';
import '../paradise/unit_link.dart';
import '../services/app_state.dart';
import '../services/rom_library.dart';
import 'dongle_screen.dart';
import 'hardware_screen.dart';
import 'link_screen.dart';
import 'theme.dart';

/// What is plugged into what, as a patch bay: every game of the app and the real toy have a
/// socket; a cable between two sockets is a link. Tap a socket, then another, to plug a cable
/// in; tap a cable's plug to pull it out.
class PlugboardScreen extends StatefulWidget {
  const PlugboardScreen({super.key});

  @override
  State<PlugboardScreen> createState() => _PlugboardScreenState();
}

/// A socket: a game of the app, or the real toy on the dongle.
class _Node {
  _Node.game(RomEntry e)
      : rom = e,
        id = e.id,
        name = e.name;
  _Node.toy()
      : rom = null,
        id = '#toy',
        name = 'My real toy';
  final RomEntry? rom;
  final String id, name;
  bool get isToy => rom == null;
}

class _PlugboardScreenState extends State<PlugboardScreen> {
  AppState get app => AppState.instance;
  String? _picked; // the socket a cable is being pulled from
  bool _busy = false;
  String? _note;

  static const double _row = 76, _jackX = 46;

  @override
  void initState() {
    super.initState();
    app.addListener(_changed);
    app.serial.addListener(_changed);
  }

  @override
  void dispose() {
    app.removeListener(_changed);
    app.serial.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  List<_Node> get _nodes => [
        for (final e in app.library.entries.where((e) => e.kind == RomKind.paradise)) _Node.game(e),
        _Node.toy(),
      ];

  /// The cable there is now: the two sockets it joins, or null.
  (String, String)? get _cable {
    final a = app.focused;
    if (a == null || app.link == null) return null;
    if (app.link is UnitLink) return (a, '#toy');
    final b = app.partnerRom;
    return b == null ? null : (a, b.id == a ? '$a#2' : b.id);
  }

  Future<void> _tap(_Node n) async {
    if (_busy) return;
    final cable = _cable;
    // a tap on a plugged socket pulls the cable out
    if (cable != null && (cable.$1 == n.id || cable.$2 == n.id) && _picked == null) {
      await _run(() async {
        await app.unlink();
        _note = 'Unplugged.';
      });
      return;
    }
    if (_picked == null) {
      if (n.isToy && !app.serial.connected) {
        _note = 'The toy is not connected yet: connect your dongle first.';
        setState(() {});
        await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const HardwareScreen()));
        return;
      }
      setState(() {
        _picked = n.id;
        _note = 'Now tap what ${n.name} plugs into.';
      });
      return;
    }
    final from = _nodes.firstWhere((x) => x.id == _picked);
    _picked = null;
    if (from.id == n.id) {
      setState(() => _note = null);
      return;
    }
    // the game end of the cable is the game on screen; a toy cannot be both ends
    final game = from.isToy ? n : from, other = from.isToy ? from : n;
    if (game.isToy) {
      setState(() => _note = 'One end of a cable is a game of the app.');
      return;
    }
    await _run(() async {
      final err = await app.playParadise(game.rom!);
      if (err != null) {
        _note = err == 'key' ? '${game.name} needs its device key first: open it once from the games.' : err;
        return;
      }
      final r = other.isToy ? await app.linkUnit() : await app.linkPartner(other.rom!);
      _note = r ?? '${game.name} is plugged into ${other.name}.';
    });
  }

  Future<void> _run(Future<void> Function() f) async {
    setState(() => _busy = true);
    try {
      await f();
    } catch (e) {
      _note = '$e';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final nodes = _nodes, cable = _cable;
    int? row(String id) {
      final i = nodes.indexWhere((n) => n.id == id);
      return i < 0 ? null : i;
    }

    final ends = cable == null ? null : (row(cable.$1), row(cable.$2.replaceFirst('#2', '')));
    return Scaffold(
      appBar: AppBar(
        title: const Text('Connections'),
        actions: [
          if (cable != null)
            TextButton(
              onPressed: () {
                app.page.value = 0;
                Navigator.of(context).popUntil((r) => r.isFirst);
              },
              child: const Text('Play'),
            ),
          PopupMenuButton<Widget Function()>(
            tooltip: 'Dongle, serial, other phones',
            onSelected: (page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page())),
            itemBuilder: (_) => [
              PopupMenuItem(value: () => const DongleScreen(), child: const Text('My dongle (Tama Bridge)')),
              PopupMenuItem(value: () => const HardwareScreen(), child: const Text('Serial, Bluetooth, Wi-Fi')),
              PopupMenuItem(value: () => const LinkScreen(), child: const Text('Another phone')),
            ],
          ),
        ],
        bottom: _busy ? const PreferredSize(preferredSize: Size.fromHeight(3), child: LinearProgressIndicator()) : null,
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
          child: Text(
            _note ?? (cable == null ? 'Tap a socket, then the socket it plugs into. A cable is a link: two games of the app, or a game and your real toy.' : 'Tap a plugged socket to pull the cable out.'),
            style: const TextStyle(color: Colors.white70),
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            child: SizedBox(
              height: nodes.length * _row + 16,
              child: CustomPaint(
                foregroundPainter: _Cables(ends, _row, _jackX),
                child: Column(children: [
                  for (final n in nodes) SizedBox(height: _row, child: _socket(n, cable)),
                ]),
              ),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _socket(_Node n, (String, String)? cable) {
    final plugged = cable != null && (cable.$1 == n.id || cable.$2.replaceFirst('#2', '') == n.id);
    final picked = _picked == n.id;
    final running = !n.isToy && app.games.containsKey(n.id);
    final ready = n.isToy ? app.serial.connected : true;
    final state = n.isToy
        ? (app.serial.connected ? 'On the dongle (${app.serial.transport?.label ?? 'serial'})' : 'Not connected: tap to connect the dongle')
        : plugged
            ? 'Linked'
            : running
                ? 'Running'
                : 'Ready';
    return InkWell(
      onTap: () => _tap(n),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xFF23212B),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: picked ? kAmber : plugged ? Colors.greenAccent : Colors.white12, width: picked || plugged ? 2 : 1),
          ),
          child: Row(children: [
            const SizedBox(width: 12),
            Icon(n.isToy ? Icons.egg_rounded : Icons.videogame_asset_rounded, color: ready ? Colors.white70 : Colors.white24),
            const SizedBox(width: 12),
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(n.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                Text(state, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: Colors.white54)),
              ]),
            ),
            // the socket
            Container(
              width: 30,
              height: 30,
              margin: const EdgeInsets.only(right: _jackX - 15 - 12),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.black,
                border: Border.all(color: picked ? kAmber : plugged ? Colors.greenAccent : Colors.white38, width: 3),
              ),
              child: plugged || picked ? Center(child: Container(width: 12, height: 12, decoration: BoxDecoration(shape: BoxShape.circle, color: picked ? kAmber : Colors.greenAccent))) : null,
            ),
          ]),
        ),
      ),
    );
  }
}

/// The cable between two rows: it leaves both sockets to the right and hangs between them.
class _Cables extends CustomPainter {
  _Cables(this.ends, this.row, this.jackX);
  final (int?, int?)? ends;
  final double row, jackX;

  @override
  void paint(Canvas canvas, Size size) {
    final e = ends;
    if (e == null || e.$1 == null || e.$2 == null) return;
    final x = size.width - jackX;
    final y1 = e.$1! * row + row / 2, y2 = e.$2! * row + row / 2;
    final same = e.$1 == e.$2;
    final bulge = math.min(jackX - 6, 14 + (y2 - y1).abs() * 0.12);
    final path = Path()..moveTo(x, y1);
    if (same) {
      // a game linked with a second copy of itself: a loop on its own socket
      path.cubicTo(x + bulge * 2, y1 - 26, x + bulge * 2, y1 + 26, x, y1);
    } else {
      path.cubicTo(x + bulge * 2.2, y1, x + bulge * 2.2, y2, x, y2);
    }
    canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 7
          ..strokeCap = StrokeCap.round
          ..color = Colors.black54);
    canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4
          ..strokeCap = StrokeCap.round
          ..color = Colors.greenAccent);
  }

  @override
  bool shouldRepaint(_Cables old) => old.ends != ends;
}
