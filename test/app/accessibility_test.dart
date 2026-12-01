import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mindfriend/features/support/support_screen.dart';

import '../helpers.dart';

Future<void> _expectGuidelines(WidgetTester tester) async {
  final handle = tester.ensureSemantics();
  await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
  await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
  await expectLater(tester, meetsGuideline(textContrastGuideline));
  handle.dispose();
}

void main() {
  group('UX12 accessibility guidelines', () {
    for (final brightness in Brightness.values) {
      testWidgets('home shell (${brightness.name})', (tester) async {
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        await pumpApp(tester, locale: const Locale('en'));
        await _expectGuidelines(tester);
      });

      testWidgets('support screen (${brightness.name})', (tester) async {
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        await pumpApp(
          tester,
          locale: const Locale('en'),
          home: const SupportScreen(),
        );
        await _expectGuidelines(tester);
      });
    }
  });

  group('UX11 200% text at 360dp has no overflow', () {
    for (final code in ['ru', 'kk', 'en']) {
      testWidgets('shell and support in $code', (tester) async {
        await pumpApp(tester, locale: Locale(code), textScale: 2.0);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byType(SupportButton));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  });
}
