import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/core/time/local_date.dart';
import 'package:mindfriend/data/journal/journal_repository.dart';
import 'package:mindfriend/data/local_export.dart';
import 'package:mindfriend/data/workspace/key_store.dart';
import 'package:mindfriend/data/workspace/workspace_manager.dart';

import 'db_test_utils.dart';

void main() {
  test(
    'ART-05 export includes decrypted journal and user tables only',
    () async {
      final manager = testManager();
      final ws = await manager.createGuest();
      final journal = JournalRepository(
        ws.db,
        key: ws.journalKey,
        now: () => 1,
      );
      journal.add('synthetic note', date: LocalDate(2026, 12, 1));
      final data = buildLocalExport(ws.db, journal: journal, exportedAt: 5);
      final json = jsonEncode(data);
      expect(json, contains('synthetic note'));
      final tables = (data['tables']! as Map).keys;
      expect(tables, containsAll(['enrollment', 'task_event', 'check_in']));
      expect(tables, isNot(contains('content_package')));
      expect(tables, isNot(contains('journal_entry')));
      manager.close();
    },
  );

  test('delete removes files, keys and registry entry', () async {
    final dir = tempDir();
    final keys = InMemoryKeyStore();
    final manager = testManager(dir: dir, keys: keys);
    final ws = await manager.createGuest();
    final file = manager.registry.databaseFile(ws.workspaceId);
    expect(file.existsSync(), isTrue);
    await manager.deleteCurrent();
    expect(file.existsSync(), isFalse);
    expect(keys.keys, isEmpty);
    expect(await manager.openCurrent(), isA<NoWorkspace>());
  });
}
