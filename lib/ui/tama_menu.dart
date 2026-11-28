import 'package:material_ui/material_ui.dart';

import '../emu/rom_info.dart';
import '../paradise/paradise_machine.dart';
import '../services/app_state.dart';
import '../services/rom_library.dart';
import 'care_sheet.dart';
import 'device_screen.dart';
import 'memory_screen.dart';
import 'plugboard_screen.dart';
import 'saves_screen.dart';

/// Everything about one Tama in one place: look after it, leave it with the nanny, change its
/// save, look into its memory, link it, put it on the toy.
class TamaMenu extends StatefulWidget {
  const TamaMenu({super.key});

  @override
  State<TamaMenu> createState() => _TamaMenuState();
}

class _TamaMenuState extends State<TamaMenu> {
  AppState get app => AppState.instance;
  RomEntry? _game;
  bool _busy = false;

  List<RomEntry> get _games => app.library.entries.where((e) => e.kind == RomKind.paradise).toList();

  @override
  void initState() {
    super.initState();
    app.addListener(_changed);
    final g = _games;
    final last = app.prefs.getString('lastToy');
    _game = g.where((e) => e.id == app.focused).firstOrNull ?? g.where((e) => e.id == last).firstOrNull ?? g.firstOrNull;
  }

  @override
  void dispose() {
    app.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// The game's console, started in the background when it is not running yet.
  Future<ParadiseMachine?> _machine() async {
    final e = _game;
    if (e == null) return null;
    if (!app.games.containsKey(e.id)) {
      setState(() => _busy = true);
      final err = await app.playParadise(e, focus: false);
      if (mounted) setState(() => _busy = false);
      if (err != null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err == 'key' ? 'This game needs its device key first: open it once from the games.' : err)));
        }
        return null;
      }
    }
    return app.games[e.id];
  }

  void _go(Widget w) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => w));

  @override
  Widget build(BuildContext context) {
    final games = _games, e = _game;
    final nanny = e != null && app.nanny(e.id);
    Widget item(IconData icon, Color c, String title, String sub, VoidCallback? onTap, {Widget? trailing}) => Card(
          child: ListTile(
            leading: CircleAvatar(backgroundColor: c, child: Icon(icon, color: Colors.white)),
            title: Text(title),
            subtitle: Text(sub),
            trailing: trailing,
            onTap: _busy ? null : onTap,
          ),
        );
    return Scaffold(
      appBar: AppBar(
        title: const Text('My Tama'),
        bottom: _busy ? const PreferredSize(preferredSize: Size.fromHeight(3), child: LinearProgressIndicator()) : null,
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 24), children: [
        if (games.isEmpty)
          const Padding(padding: EdgeInsets.all(16), child: Text('No Paradise game yet: add a ROM under Tools → ROMs.'))
        else ...[
          Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: DropdownButton<String>(
                isExpanded: true,
                underline: const SizedBox.shrink(),
                value: e?.id,
                items: [for (final g in games) DropdownMenuItem(value: g.id, child: Text('${g.name}${app.games.containsKey(g.id) ? '  · running' : ''}'))],
                onChanged: (id) => setState(() => _game = games.firstWhere((g) => g.id == id)),
              ),
            ),
          ),
          item(Icons.favorite_rounded, const Color(0xFFFF4F9A), 'Care', 'Feed, play, cure, clean, sleep and wake; its hunger and happiness live.', () async {
            final m = await _machine();
            if (m != null && context.mounted) await showCare(context, m, e!.id);
          }),
          item(
            Icons.child_care,
            const Color(0xFF2EC4B6),
            'Nanny',
            nanny
                ? 'On: she feeds, plays, cures and cleans when it is needed and tells you what she did.'
                : 'Off. On: she looks after it while you are away and tells you what she did; its calls still reach you.',
            () async {
              final m = await _machine();
              if (m != null) await app.setNanny(e!.id, !nanny);
            },
            trailing: Switch(
              value: nanny,
              onChanged: _busy
                  ? null
                  : (v) async {
                      final m = await _machine();
                      if (m != null) await app.setNanny(e!.id, v);
                    },
            ),
          ),
          item(Icons.edit_rounded, const Color(0xFF42A5F5), 'Change the save', 'Level, which Tama it is, its care; backups; from and to the toy.', () => _go(const SavesScreen())),
          item(Icons.grid_on_rounded, const Color(0xFF7B5CFF), 'Memory map', 'Its memory live, one square a byte: watch, change, hold.', () async {
            final m = await _machine();
            if (m != null && mounted) _go(MemoryScreen(machine: m, gameKey: e!.id));
          }),
          item(Icons.hub_rounded, const Color(0xFF26A69A), 'Connections', 'Plug it into another game or into your real toy.', () => _go(const PlugboardScreen())),
          item(Icons.egg_rounded, const Color(0xFF2F6BFF), 'My toy', 'Change the ROM on the toy, back it up, set its clock.', () => _go(const DeviceScreen())),
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 12, 4, 0),
            child: Text('The nanny and the care work on games that run in this app (also in the background). A real toy looks after itself only while its game is played here.',
                style: TextStyle(fontSize: 12, color: Colors.white54)),
          ),
        ],
      ]),
    );
  }
}
