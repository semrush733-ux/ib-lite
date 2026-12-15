import 'package:b1gtv/input_mode.dart';
import 'package:b1gtv/search_pad.dart';
import 'package:b1gtv/store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('the keyboard keeps its focus while the arrows move over the keys', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await Store.init();
    InputMode.remote = true;
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(onPressed: () => showSearchPad(context, ''), child: const Text('open')),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));

    Finder focused() => find.descendant(of: find.byElementPredicate((e) => e == FocusManager.instance.primaryFocus!.context), matching: find.byType(Text));
    // a  down  g  down  m  down  s  down  y  down  5
    for (final want in ['g', 'm', 's', 'y', '5']) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.descendant(of: find.byElementPredicate((e) => e == FocusManager.instance.primaryFocus!.context), matching: find.text(want)), findsOneWidget, reason: 'down should reach $want');
    }
    expect(focused().evaluate().length, 1);

    // After every arrow press the focus sits on one key (or button), never on the whole screen.
    for (final k in [
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowLeft,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowUp,
    ]) {
      await tester.sendKeyEvent(k);
      await tester.pump(const Duration(milliseconds: 300));
      final focus = FocusManager.instance.primaryFocus;
      expect(focus, isNotNull);
      final texts = find.descendant(of: find.byElementPredicate((e) => e == focus!.context), matching: find.byType(Text));
      expect(texts.evaluate().length, lessThanOrEqualTo(2), reason: 'focus must be on a single key, not on a big area');
    }
  });
}
