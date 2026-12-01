import 'dart:convert';
import 'dart:io';

/// Non-sensitive index of local workspaces: ids and file names only.
/// Lives next to the databases; never contains keys or user content.
/// Uses synchronous file IO: the file is tiny and this keeps widget tests
/// deterministic under fake async.
class WorkspaceRegistry {
  WorkspaceRegistry(this.directory);

  final Directory directory;

  File get _file => File('${directory.path}/workspaces.json');

  Future<RegistryState> load() async {
    if (!_file.existsSync()) {
      return const RegistryState(current: null, workspaces: []);
    }
    final json = jsonDecode(_file.readAsStringSync()) as Map<String, dynamic>;
    return RegistryState(
      current: json['current'] as String?,
      workspaces: [
        for (final w
            in (json['workspaces'] as List<dynamic>)
                .cast<Map<String, dynamic>>())
          WorkspaceEntry(
            id: w['id'] as String,
            kind: w['kind'] as String,
            accountId: w['accountId'] as String?,
          ),
      ],
    );
  }

  Future<void> save(RegistryState state) async {
    directory.createSync(recursive: true);
    final tmp = File('${_file.path}.tmp');
    tmp.writeAsStringSync(
      jsonEncode({
        'current': state.current,
        'workspaces': [
          for (final w in state.workspaces)
            {'id': w.id, 'kind': w.kind, 'accountId': ?w.accountId},
        ],
      }),
      flush: true,
    );
    tmp.renameSync(_file.path);
  }

  File databaseFile(String workspaceId) =>
      File('${directory.path}/ws_$workspaceId.db');
}

class RegistryState {
  const RegistryState({required this.current, required this.workspaces});

  final String? current;
  final List<WorkspaceEntry> workspaces;
}

class WorkspaceEntry {
  const WorkspaceEntry({required this.id, required this.kind, this.accountId});

  final String id;
  final String kind;

  /// Server account id for an account workspace; a pseudonymous UUID, not
  /// an e-mail (the registry holds no user content).
  final String? accountId;
}
