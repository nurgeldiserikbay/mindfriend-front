import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mindfriend/data/journal/journal_repository.dart';

import 'session_harness.dart';

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('U14 add, edit and delete a journal entry', (tester) async {
    final session = await pumpSessionApp(tester, locale: const Locale('en'));
    await tapTab(tester, 'Progress');
    await _tap(tester, find.byKey(const Key('open-journal')));
    expect(find.text('No entries yet'), findsOneWidget);

    await _tap(tester, find.byKey(const Key('journal-add')));
    await tester.enterText(find.byKey(const Key('journal-text')), 'first note');
    await _tap(tester, find.byKey(const Key('journal-save')));
    expect(find.text('first note'), findsOneWidget);

    await _tap(tester, find.text('first note'));
    await tester.enterText(find.byKey(const Key('journal-text')), 'edited');
    await _tap(tester, find.byKey(const Key('journal-save')));
    expect(find.text('edited'), findsOneWidget);
    expect(session.journal!.list().single.revision, 2);

    await _tap(tester, find.text('edited'));
    await _tap(tester, find.byKey(const Key('journal-delete')));
    await _tap(tester, find.text('Delete entry').last);
    expect(session.journal!.list(), isEmpty);
    expect(find.text('No entries yet'), findsOneWidget);
  });

  testWidgets('UX16 leaving with unsaved text asks first', (tester) async {
    final session = await pumpSessionApp(tester, locale: const Locale('en'));
    await tapTab(tester, 'Progress');
    await _tap(tester, find.byKey(const Key('open-journal')));
    await _tap(tester, find.byKey(const Key('journal-add')));
    await tester.enterText(find.byKey(const Key('journal-text')), 'draft');
    await tester.pump();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Leave without saving?'), findsOneWidget);
    await _tap(tester, find.text('Cancel'));
    expect(find.text('draft'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Leave'));
    expect(find.text('No entries yet'), findsOneWidget);
    expect(session.journal!.list(), isEmpty);
  });

  testWidgets('ART artifact added from a done task', (tester) async {
    final session = await pumpSessionApp(tester, locale: const Locale('en'));
    session.programs!.enroll(
      programId: 'P02',
      withBaseline: false,
      today: session.today,
      timezone: 'Asia/Almaty',
    );
    session.changed();
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Выбрать одну значимую задачу'));
    expect(find.byKey(const Key('artifact-edit')), findsNothing);
    await _tap(tester, find.text('Start'));
    await _tap(tester, find.byKey(const Key('artifact-edit')));
    await tester.enterText(find.byKey(const Key('journal-text')), 'my step');
    await _tap(tester, find.byKey(const Key('journal-save')));
    expect(find.byKey(const Key('artifact-text')), findsOneWidget);
    final occ = session.programs!.occurrencesOn(session.today).single;
    expect(session.journal!.artifactFor(occ.id)!.text, 'my step');
    expect(session.journal!.list(kind: JournalKind.taskArtifact), hasLength(1));
  });

  testWidgets('observation: "don\'t know" is stored as missing', (
    tester,
  ) async {
    final session = await pumpSessionApp(tester, locale: const Locale('en'));
    session.programs!.enroll(
      programId: 'P02',
      withBaseline: false,
      today: session.today,
      timezone: 'Asia/Almaty',
    );
    session.changed();
    await tapTab(tester, 'Progress');
    expect(
      find.text(
        'A comparison appears only if the program started with an observation period.',
      ),
      findsOneWidget,
    );
    await _tap(tester, find.byKey(const Key('observation-unknown')));
    expect(find.text("Marked today: don't know"), findsOneWidget);
    var row = session.database!.db.select('SELECT * FROM observation').single;
    expect([row['coverage'], row['value']], ['missing', null]);

    await tester.enterText(find.byKey(const Key('observation-value')), '3');
    await _tap(tester, find.byKey(const Key('observation-save')));
    expect(find.text('Recorded today: 3'), findsOneWidget);
    row = session.database!.db.select('SELECT * FROM observation').single;
    expect([row['coverage'], row['value'], row['revision']], ['full', 3, 2]);

    await tester.enterText(find.byKey(const Key('observation-value')), '5000');
    await _tap(tester, find.byKey(const Key('observation-save')));
    expect(
      find.text("This value can't be saved. Please check the number."),
      findsOneWidget,
    );
  });
}
