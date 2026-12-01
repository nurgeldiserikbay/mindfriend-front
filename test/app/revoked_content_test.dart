import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mindfriend/core/catalog/signed_release.dart';
import 'package:mindfriend/core/engine/task_transitions.dart';
import 'package:mindfriend/data/catalog_repository.dart';

import '../core/catalog_signing.dart';
import 'session_harness.dart';

void main() {
  testWidgets('UX18 revoked content: notice instead of steps, cannot start', (
    tester,
  ) async {
    final session = await pumpSessionApp(tester, locale: const Locale('en'));
    final e = session.programs!.enroll(
      programId: 'P02',
      withBaseline: false,
      today: session.today,
      timezone: 'Asia/Almaty',
    );
    session.changed();
    await tester.pumpAndSettle();
    final occ = session.programs!.occurrencesOn(session.today).single;
    // Revoke after the task exists; in-progress work must stay reachable.
    session.programs!.tasks.apply(
      operationId: 'op-start',
      occurrenceId: occ.id,
      type: TaskEventType.inProgress,
      expectedRevision: occ.revision,
    );
    final db = session.database!.db;
    final hash =
        db
                .select(
                  "SELECT hash FROM content_package WHERE program_id = 'P02'",
                )
                .first['hash']
            as String;
    final signer = await tester.runAsync(TestSigner.create);
    final release = await tester.runAsync(() async {
      final verifier = CatalogVerifier({'k-1': signer!.spki});
      return verifier.verify(
        await signer.sign(
          releaseDoc(
            1,
            issuedAt: DateTime.now().toUtc(),
            revocations: [
              {
                'programId': 'P02',
                'locale': 'ru',
                'version': 1,
                'contentHash': hash,
                'revokedAt': DateTime.now().toUtc().toIso8601String(),
              },
            ],
          ),
        ),
      );
    });
    CatalogRepository(
      db,
      now: () => DateTime.now().millisecondsSinceEpoch,
    ).apply(release!, today: session.today);
    expect(session.programs!.contentUsable(e.id), isFalse);
    session.changed();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Выбрать одну значимую задачу'));
    await tester.pumpAndSettle();
    expect(find.textContaining('withdrawn'), findsOneWidget);
    expect(find.text('Start'), findsNothing);
    expect(find.text('Mark as done'), findsNothing);
    expect(find.text('Remove from plan'), findsOneWidget);
  });
}
