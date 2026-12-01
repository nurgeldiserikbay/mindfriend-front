import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/data/workspace/key_store.dart';
import 'package:mindfriend/data/workspace/workspace_manager.dart';
import 'package:mindfriend/data/workspace/workspace_registry.dart';

Directory tempDir() {
  final dir = Directory.systemTemp.createTempSync('mf_test_');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return dir;
}

WorkspaceManager testManager({Directory? dir, InMemoryKeyStore? keys}) {
  return WorkspaceManager(
    registry: WorkspaceRegistry(dir ?? tempDir()),
    keyStore: keys ?? InMemoryKeyStore(),
    now: () => 1764590400000, // 2025-12-01T12:00:00Z, synthetic
  );
}
