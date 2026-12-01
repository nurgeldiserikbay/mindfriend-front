import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mindfriend/app/settings_controller.dart';
import 'package:mindfriend/features/support/support_screen.dart';

import '../helpers.dart';

final _digits = RegExp(r'\d');

void main() {
  testWidgets('CR-02: no country selected shows generic text and no number', (
    tester,
  ) async {
    await pumpApp(
      tester,
      locale: const Locale('en'),
      home: const SupportScreen(),
    );
    expect(find.textContaining('local emergency service'), findsOneWidget);
    expect(find.textContaining('Choose a country'), findsOneWidget);
    final texts = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data ?? '');
    expect(
      texts.where(_digits.hasMatch),
      isEmpty,
      reason: 'no invented numbers',
    );
  });

  testWidgets(
    'CR-03: country without verified entries keeps generic text only',
    (tester) async {
      final settings = await pumpApp(
        tester,
        locale: const Locale('ru'),
        home: const SupportScreen(),
      );
      settings.setSupportCountry(SupportCountry.kz);
      await tester.pumpAndSettle();
      expect(find.textContaining('нет проверенных контактов'), findsOneWidget);
      expect(find.textContaining('экстренную службу'), findsOneWidget);
      final texts = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data ?? '');
      expect(texts.where(_digits.hasMatch), isEmpty);
    },
  );
}
