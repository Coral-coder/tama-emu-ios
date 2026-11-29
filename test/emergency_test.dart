import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tama_tools/paradise/paradise_core.dart';
import 'package:tama_tools/paramix/emergency.dart';

// The hook put in by the app is the one of tool/emergency/hook.py (tried in the emulator).
// HOOK_ROM names a dump, HOOK_REF what hook.py made of it; skipped without them.
void main() {
  test('the app puts the same hook into a ROM as the tool', () {
    final rom = Platform.environment['HOOK_ROM'], ref = Platform.environment['HOOK_REF'];
    final core = ParadiseCore.instance;
    if (rom == null || ref == null || core == null) {
      markTestSkipped('no dump / core');
      return;
    }
    final hook = File('tool/emergency/hook.bin').readAsBytesSync();
    final h = ParadiseHandle(core);
    expect(h.load(rom, 0x5AAF34FB), 1);
    final plain = h.memRead(2, 0, 0x10000);
    h.dispose();
    final b = File(rom).readAsBytesSync();
    final out = withEmergency(b, plain, hook)!;
    final want = File(ref).readAsBytesSync();
    // (the tool also writes the rescue area at 0xFF0000; the app's write does that itself)
    expect(Uint8List.sublistView(out, 0, 0xFF0000), Uint8List.sublistView(want, 0, 0xFF0000));
    expect(hasEmergency(out, hook), isTrue);
    expect(hasEmergency(b, hook), isFalse);
    expect(withEmergency(out, plain, hook), isNull); // not twice: the sum no longer fits the plain program
  });

  test('a try-out ROM gets the reset toggle', () {
    final rom = Platform.environment['TRY_ROM'], ref = Platform.environment['TRY_REF'];
    final core = ParadiseCore.instance;
    if (rom == null || ref == null || core == null) {
      markTestSkipped('no dump / core');
      return;
    }
    final hook = File('tool/emergency/hook.bin').readAsBytesSync();
    final h = ParadiseHandle(core);
    expect(h.load(rom, 0x5AAF34FB), 1);
    expect(h.screenSize(), (128, 128)); // it says itself that it sits on the Paradise's board
    final plain = h.memRead(2, 0, 0x10000);
    h.dispose();
    final b = File(rom).readAsBytesSync();
    expect(madeForTheToy(b), isTrue);
    final out = withEmergency(b, plain, hook, toggle: true)!;
    final want = File(ref).readAsBytesSync();
    expect(Uint8List.sublistView(out, 0, 0xFF0000), Uint8List.sublistView(want, 0, 0xFF0000));
  });
}
