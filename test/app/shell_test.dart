import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mindfriend/features/support/support_screen.dart';

import '../helpers.dart';

void main() {
  group('UX01/UX14 shell in every locale', () {
    for (final (code, today, help) in [
      ('ru', 'Сегодня', 'Помощь'),
      ('kk', 'Бүгін', 'Көмек'),
      ('en', 'Today', 'Help'),
    ]) {
      testWidgets('renders $code without network or account', (tester) async {
        await pumpApp(tester, locale: Locale(code));
        expect(find.text(today), findsWidgets);
        expect(find.text(help), findsOneWidget);
      });
    }
  });

  testWidgets('BR-20: quick support reachable from every primary tab', (
    tester,
  ) async {
    await pumpApp(tester, locale: const Locale('en'));
    for (final tab in ['Today', 'Programs', 'Progress', 'Settings']) {
      await tester.tap(
        find.descendant(
          of: find.byType(NavigationBar),
          matching: find.text(tab),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SupportButton), findsOneWidget, reason: tab);
      await tester.tap(find.byType(SupportButton));
      await tester.pumpAndSettle();
      expect(find.byType(SupportScreen), findsOneWidget);
      await tester.tap(find.text('Go back'));
      await tester.pumpAndSettle();
      expect(find.byType(SupportScreen), findsNothing);
    }
  });

  testWidgets('BR-18: progress empty state never claims zero', (tester) async {
    await pumpApp(tester, locale: const Locale('en'));
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('Progress'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('does not mean zero'), findsOneWidget);
    expect(find.textContaining('%'), findsNothing);
  });

  testWidgets('language switch applies immediately and keeps tab', (
    tester,
  ) async {
    final settings = await pumpApp(tester, locale: const Locale('en'));
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('Settings'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Қазақша'));
    await tester.pumpAndSettle();
    expect(settings.locale, const Locale('kk'));
    expect(find.text('Баптаулар'), findsWidgets);
  });
}
