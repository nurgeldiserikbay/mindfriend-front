import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mindfriend/core/engine/scheduler.dart';
import 'package:mindfriend/features/exercise/exercise_screen.dart';

import 'session_harness.dart';

void main() {
  testWidgets('U03→U04 skip baseline → Today shows first card at 18:00', (
    tester,
  ) async {
    final session = await pumpSessionApp(tester, locale: const Locale('ru'));
    await tapTab(tester, 'Программы');
    expect(find.text('Выберите программу'), findsOneWidget);
    await tester.tap(find.text('Прокрастинация'));
    await tester.pumpAndSettle();
    expect(find.text('Черновик без клинической проверки'), findsOneWidget);
    expect(find.text('Когда остановиться'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Выбрать эту программу'), 100);
    await tester.tap(find.text('Выбрать эту программу'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Пропустить и начать задания'));
    await tester.pumpAndSettle();

    expect(
      session.programs!.currentEnrollment()!.state,
      EnrollmentState.active,
    );
    expect(find.text('Текущая программа'), findsOneWidget);

    await tapTab(tester, 'Сегодня');
    expect(find.text('Выбрать одну значимую задачу'), findsOneWidget);
    expect(find.textContaining('18:00'), findsOneWidget);

    await tester.tap(find.text('Выбрать одну значимую задачу'));
    await tester.pumpAndSettle();
    expect(find.byType(ExerciseScreen), findsOneWidget);
    expect(find.textContaining('Выберите одну важную задачу'), findsOneWidget);
    expect(find.text('Помощь'), findsOneWidget);
  });

  testWidgets('BR-T04 baseline: Today has no tasks until explicit start', (
    tester,
  ) async {
    final session = await pumpSessionApp(tester, locale: const Locale('en'));
    session.programs!.enroll(
      programId: 'P01',
      withBaseline: true,
      today: session.today,
      timezone: 'Asia/Almaty',
    );
    session.changed();
    await tester.pumpAndSettle();
    expect(find.text('Observation in progress'), findsOneWidget);

    await tapTab(tester, 'Programs');
    expect(find.text('Observation day 1 of 7'), findsOneWidget);
    expect(
      find.text('Program texts are available in Russian only for now.'),
      findsNothing,
    );
    await tester.tap(find.text('Start tasks'));
    await tester.pumpAndSettle();
    await tapTab(tester, 'Today');
    expect(find.text('Выбрать одно приложение и личную цель'), findsOneWidget);
  });

  testWidgets('HOLD-10: hold disables program choice with explanation', (
    tester,
  ) async {
    final session = await pumpSessionApp(tester, locale: const Locale('en'));
    session.database!.db.execute(
      'UPDATE safety_control SET hold = 1, hold_epoch = 1',
    );
    session.changed();
    await tapTab(tester, 'Programs');
    expect(find.byKey(const Key('hold-blocks-enroll')), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Прокрастинация'), 100);
    final tile = tester.widget<ListTile>(
      find.widgetWithText(ListTile, 'Прокрастинация'),
    );
    expect(tile.enabled, isFalse);
  });

  testWidgets('stage boundary needs explicit acceptance in UI', (tester) async {
    var now = fixedNow;
    final session = await pumpSessionApp(
      tester,
      locale: const Locale('en'),
      now: () => now,
    );
    session.programs!.enroll(
      programId: 'P03',
      withBaseline: false,
      today: session.today,
      timezone: 'Asia/Almaty',
    );
    for (var i = 0; i < 3; i++) {
      session.programs!.generateToday(today: session.today);
      now += const Duration(days: 1).inMilliseconds;
    }
    session.changed();
    await tapTab(tester, 'Programs');
    expect(find.text('Stage finished'), findsOneWidget);
    await tester.tap(find.text('Go to the next stage'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Stage: practice'), findsOneWidget);
    await tapTab(tester, 'Today');
    expect(find.text('Убрать один отвлекающий стимул'), findsOneWidget);
  });
}
