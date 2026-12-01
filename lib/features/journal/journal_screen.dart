import 'package:material_ui/material_ui.dart';

import '../../app/session.dart';
import '../../app/theme.dart';
import '../../data/journal/journal_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../widgets/confirm_dialog.dart';
import '../../widgets/empty_state.dart';

/// U14 Journal: local, encrypted, optional. No sync before accounts (S4)
/// and never without separate diary consent. Key unavailable → locked,
/// entries kept, no reset.
class JournalScreen extends StatelessWidget {
  const JournalScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final session = SessionScope.maybeOf(context)!;
    final journal = session.journal!;
    final Widget body;
    if (!journal.available) {
      body = EmptyState(
        key: const Key('journal-locked'),
        title: l10n.journalLockedTitle,
        body: l10n.journalLockedBody,
      );
    } else {
      final entries = journal.list();
      body = entries.isEmpty
          ? EmptyState(
              title: l10n.journalEmptyTitle,
              body: l10n.journalEmptyBody,
            )
          : ListView(
              padding: const EdgeInsets.all(AppTheme.spacing * 2),
              children: [
                Text(l10n.journalPrivacyNote),
                const SizedBox(height: AppTheme.spacing * 2),
                for (final e in entries) _EntryTile(session: session, entry: e),
              ],
            );
    }
    return Scaffold(
      appBar: AppBar(title: Text(l10n.journalTitle)),
      body: body,
      floatingActionButton: journal.available
          ? FloatingActionButton.extended(
              key: const Key('journal-add'),
              icon: const Icon(Icons.add),
              label: Text(l10n.journalAdd),
              onPressed: () => openJournalEditor(context, session),
            )
          : null,
    );
  }
}

class _EntryTile extends StatelessWidget {
  const _EntryTile({required this.session, required this.entry});

  final AppSession session;
  final JournalEntryView entry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final date = entry.localDate;
    final subtitle = [
      if (date != null)
        MaterialLocalizations.of(context)
            .formatMediumDate(DateTime(date.year, date.month, date.day)),
      if (entry.kind == JournalKind.taskArtifact) l10n.journalTaskArtifact,
    ].join(' · ');
    return Card(
      child: ListTile(
        title: Text(
          entry.text ?? l10n.journalUnreadable,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: subtitle.isEmpty ? null : Text(subtitle),
        onTap: entry.readable
            ? () => openJournalEditor(context, session, entry: entry)
            : null,
      ),
    );
  }
}

Future<void> openJournalEditor(
  BuildContext context,
  AppSession session, {
  JournalEntryView? entry,
  String? occurrenceId,
  String? hint,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => SessionScope(
      session: session,
      child: JournalEditorScreen(
        entry: entry,
        occurrenceId: occurrenceId,
        hint: hint,
      ),
    ),
  ),
);

/// Add or edit one entry. Unsaved text stays in memory only; leaving with
/// changes asks first (UX16).
class JournalEditorScreen extends StatefulWidget {
  const JournalEditorScreen({
    super.key,
    this.entry,
    this.occurrenceId,
    this.hint,
  });

  final JournalEntryView? entry;
  final String? occurrenceId;
  final String? hint;

  @override
  State<JournalEditorScreen> createState() => _JournalEditorScreenState();
}

class _JournalEditorScreenState extends State<JournalEditorScreen> {
  late final TextEditingController _text = TextEditingController(
    text: widget.entry?.text ?? '',
  );

  bool _closing = false;

  bool get _dirty => _text.text.trim() != (widget.entry?.text ?? '').trim();

  /// Leaves after a save or delete without the unsaved-changes prompt.
  void _close() {
    setState(() => _closing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _save() {
    final l10n = AppLocalizations.of(context);
    final session = SessionScope.maybeOf(context)!;
    final journal = session.journal!;
    final text = _text.text.trim();
    if (text.isEmpty) return;
    try {
      final entry = widget.entry;
      if (entry == null) {
        journal.add(
          text,
          date: session.today,
          occurrenceId: widget.occurrenceId,
        );
      } else {
        journal.update(entry.id, text, expectedRevision: entry.revision);
      }
    } on JournalStale {
      _snack(l10n.errorStale);
      return;
    } on JournalLocked {
      _snack(l10n.journalLockedTitle);
      return;
    }
    session.changed();
    _close();
  }

  Future<void> _delete() async {
    final l10n = AppLocalizations.of(context);
    final session = SessionScope.maybeOf(context)!;
    final entry = widget.entry!;
    final ok = await confirmAction(
      context,
      title: l10n.journalDelete,
      body: l10n.journalDeleteBody,
      confirmLabel: l10n.journalDelete,
    );
    if (!ok || !mounted) return;
    try {
      session.journal!.delete(entry.id, expectedRevision: entry.revision);
    } on JournalStale {
      _snack(l10n.errorStale);
      return;
    }
    session.changed();
    if (mounted) _close();
  }

  void _snack(String message) =>
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(message)));

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: _text,
      builder: (context, _) => PopScope(
        canPop: _closing || !_dirty,
        onPopInvokedWithResult: (didPop, _) async {
          if (didPop) return;
          final discard = await confirmAction(
            context,
            title: l10n.unsavedTitle,
            body: l10n.unsavedBody,
            confirmLabel: l10n.unsavedDiscard,
          );
          if (discard && context.mounted) _close();
        },
        child: Scaffold(
          appBar: AppBar(
            title: Text(
              widget.entry == null ? l10n.journalAdd : l10n.journalEdit,
            ),
            actions: [
              if (widget.entry != null)
                IconButton(
                  key: const Key('journal-delete'),
                  tooltip: l10n.journalDelete,
                  icon: const Icon(Icons.delete_outline),
                  onPressed: _delete,
                ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.all(AppTheme.spacing * 2),
            children: [
              TextField(
                key: const Key('journal-text'),
                controller: _text,
                minLines: 6,
                maxLines: null,
                maxLength: JournalRepository.maxLength,
                decoration: InputDecoration(
                  hintText: widget.hint ?? l10n.journalHint,
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: AppTheme.spacing),
              Text(
                l10n.journalPrivacyNote,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: AppTheme.spacing * 2),
              FilledButton(
                key: const Key('journal-save'),
                onPressed: _text.text.trim().isEmpty ? null : _save,
                child: Text(l10n.journalSave),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
