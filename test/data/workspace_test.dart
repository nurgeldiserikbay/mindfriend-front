import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/data/settings_repository.dart';
import 'package:mindfriend/data/workspace/key_store.dart';
import 'package:mindfriend/data/workspace/workspace_manager.dart';
import 'package:mindfriend/data/workspace/workspace_registry.dart';

import 'db_test_utils.dart';

void main() {
  test('first launch has no workspace', () async {
    expect(await testManager().openCurrent(), isA<NoWorkspace>());
  });

  test(
    'guest workspace: kind guest, no account, safety_control initialised',
    () async {
      final manager = testManager();
      final ws = await manager.createGuest();
      final row = ws.db
          .select('SELECT kind, account_id, schema_version FROM workspace')
          .single;
      expect(row['kind'], 'guest');
      expect(row['account_id'], isNull);
      final safety = ws.db
          .select('SELECT hold, hold_epoch, disable_epoch FROM safety_control')
          .single;
      expect(safety['hold'], 0);
      expect(safety['hold_epoch'], 0);
      // L07: a guest never has network outbox entries.
      expect(ws.db.select('SELECT * FROM outbox'), isEmpty);
      manager.close();
    },
  );

  test('L02 data survives restart', () async {
    final dir = tempDir();
    final keys = InMemoryKeyStore();
    final first = testManager(dir: dir, keys: keys);
    final ws = await first.createGuest();
    SettingsRepository(ws.db, now: () => 1).set('locale', 'kk');
    first.close();

    final reopened = await testManager(dir: dir, keys: keys).openCurrent();
    expect(reopened, isA<Opened>());
    final db = (reopened as Opened).database.db;
    expect(SettingsRepository(db, now: () => 1).get('locale'), 'kk');
    reopened.database.close();
  });

  test('database file is encrypted at rest (L16)', () async {
    final dir = tempDir();
    final manager = testManager(dir: dir);
    final ws = await manager.createGuest();
    SettingsRepository(
      ws.db,
      now: () => 1,
    ).set('marker', 'PLAINTEXT_CANARY_42');
    manager.close();
    final bytes = WorkspaceRegistry(dir)
        .databaseFile(ws.workspaceId)
        .readAsBytesSync();
    expect(String.fromCharCodes(bytes.take(15)), isNot('SQLite format 3'));
    expect(
      String.fromCharCodes(bytes).contains('PLAINTEXT_CANARY_42'),
      isFalse,
    );
    final registryText = File('${dir.path}/workspaces.json').readAsStringSync();
    expect(registryText.contains('PLAINTEXT_CANARY_42'), isFalse);
  });

  test('L05 missing key: KeyUnavailable, file kept, never reset', () async {
    final dir = tempDir();
    final manager = testManager(dir: dir);
    final ws = await manager.createGuest();
    manager.close();
    final file = WorkspaceRegistry(dir).databaseFile(ws.workspaceId);
    final before = file.readAsBytesSync();

    final result = await testManager(
      dir: dir,
      keys: InMemoryKeyStore(),
    ).openCurrent();
    expect(result, isA<KeyUnavailable>());
    expect(file.readAsBytesSync(), before);
  });

  test('L05 wrong key: KeyUnavailable, file kept', () async {
    final dir = tempDir();
    final keys = InMemoryKeyStore();
    final manager = testManager(dir: dir, keys: keys);
    final ws = await manager.createGuest();
    manager.close();
    keys.keys[ws.workspaceId] = generateDatabaseKey();
    final result = await testManager(dir: dir, keys: keys).openCurrent();
    expect(result, isA<KeyUnavailable>());
    expect(
      WorkspaceRegistry(dir).databaseFile(ws.workspaceId).existsSync(),
      isTrue,
    );
  });

  test('missing database file is reported, not recreated', () async {
    final dir = tempDir();
    final keys = InMemoryKeyStore();
    final manager = testManager(dir: dir, keys: keys);
    final ws = await manager.createGuest();
    manager.close();
    WorkspaceRegistry(dir).databaseFile(ws.workspaceId).deleteSync();
    final result = await testManager(dir: dir, keys: keys).openCurrent();
    expect(result, isA<DatabaseMissing>());
    expect(
      WorkspaceRegistry(dir).databaseFile(ws.workspaceId).existsSync(),
      isFalse,
    );
  });

  test(
    'L06 workspaces are isolated and switching closes the previous one',
    () async {
      final dir = tempDir();
      final keys = InMemoryKeyStore();
      final manager = testManager(dir: dir, keys: keys);
      final a = await manager.createGuest();
      SettingsRepository(a.db, now: () => 1).set('locale', 'kk');

      final b = await manager.createGuest();
      expect(a.isClosed, isTrue);
      expect(SettingsRepository(b.db, now: () => 1).get('locale'), isNull);
      expect(keys.keys[a.workspaceId], isNot(keys.keys[b.workspaceId]));

      final back = await manager.switchTo(a.workspaceId) as Opened;
      expect(b.isClosed, isTrue);
      expect(
        SettingsRepository(back.database.db, now: () => 1).get('locale'),
        'kk',
      );
      manager.close();
    },
  );
}
