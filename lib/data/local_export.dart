import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import 'journal/journal_repository.dart';

/// User data tables included in a local export (doc 16, U17). Catalog,
/// migration and OS bookkeeping tables are not user data and are left out.
const exportTables = [
  'app_setting',
  'enrollment',
  'enrollment_plan',
  'enrollment_transition',
  'task_occurrence',
  'task_event',
  'check_in',
  'observation',
  'proposal',
  'safety_control',
  'safety_operation',
  'consent',
  'restriction_rule',
];

/// Readable export of everything the user created, including decrypted
/// journal entries and task artifacts (ART-05). The result is plaintext;
/// the UI warns before sharing it.
Map<String, Object?> buildLocalExport(
  Database db, {
  required JournalRepository journal,
  required int exportedAt,
}) => {
  'format': 'mindfriend-local-export',
  'format_version': 1,
  'exported_at': exportedAt,
  'tables': {
    for (final t in exportTables)
      t: [
        for (final r in db.select('SELECT * FROM "$t"'))
          {
            for (final e in r.entries)
              e.key: e.value is Uint8List ? null : e.value,
          },
      ],
  },
  'journal_available': journal.available,
  'journal': [
    for (final e in journal.list())
      {
        'id': e.id,
        'kind': e.kind == JournalKind.journal ? 'journal' : 'task_artifact',
        'occurrence_id': e.occurrenceId,
        'revision': e.revision,
        'local_date': e.localDate?.toString(),
        'text': e.text,
        'readable': e.readable,
      },
  ],
};
