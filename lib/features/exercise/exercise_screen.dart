import 'package:material_ui/material_ui.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:uuid/uuid.dart';

import '../../app/session.dart';
import '../../app/theme.dart';
import '../../core/catalog/catalog.dart';
import '../../core/engine/task_transitions.dart';
import '../../core/time/local_date.dart';
import '../../data/program_repository.dart';
import '../../data/task_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../widgets/confirm_dialog.dart';
import '../journal/journal_screen.dart';
import '../../widgets/draft_badge.dart';
import '../programs/program_labels.dart';
import '../support/support_screen.dart';

/// U06 Exercise: read steps, start, done, skip, reschedule, remove, correct.
/// No timer and no forced completion; skipping has no consequences (doc 30).
class ExerciseScreen extends StatefulWidget {
  const ExerciseScreen({
    super.key,
    required this.card,
    required this.occurrence,
  });

  final CardDef card;
  final OccurrenceView occurrence;

  @override
  State<ExerciseScreen> createState() => _ExerciseScreenState();
}

class _ExerciseScreenState extends State<ExerciseScreen> {
  late OccurrenceView _occurrence = widget.occurrence;
  bool _busy = false;
  static const _uuid = Uuid();

  AppSession? get _session => SessionScope.maybeOf(context);

  void _refresh() {
    final repo = _session?.programs;
    if (repo == null) return;
    final fresh = repo
        .occurrences(_occurrence.enrollmentId)
        .where((o) => o.id == _occurrence.id);
    if (fresh.isNotEmpty) setState(() => _occurrence = fresh.first);
  }

  /// One operation id per user intent: a double tap replays, never duplicates.
  Future<void> _apply(
    TaskEventType type, {
    bool late = false,
    TaskStatus? correctionTo,
    LocalDate? date,
    int? minute,
    bool closeAfter = true,
  }) async {
    if (_busy) return;
    final session = _session;
    if (session == null) return;
    setState(() => _busy = true);
    final l10n = AppLocalizations.of(context);
    try {
      session.programs!.tasks.apply(
        operationId: _uuid.v4(),
        occurrenceId: _occurrence.id,
        type: type,
        expectedRevision: _occurrence.revision,
        lateConfirmed: late,
        correctionTo: correctionTo,
        rescheduleDate: date,
        rescheduleMinute: minute,
      );
      session.changed();
      if (closeAfter && mounted) {
        Navigator.of(context).pop();
        return;
      }
      _refresh();
    } on TaskConflict catch (e) {
      if (e.transitionError == TransitionError.lateConfirmationRequired &&
          mounted) {
        setState(() => _busy = false);
        final ok = await confirmAction(
          context,
          title: l10n.lateTitle,
          body: l10n.lateBody,
          confirmLabel: l10n.lateConfirm,
        );
        if (ok) await _apply(type, late: true);
        return;
      }
      _refresh();
      _showError(switch (e.kind) {
        TaskConflictKind.staleRevision => l10n.errorStale,
        TaskConflictKind.capExceeded => l10n.errorCapExceeded,
        TaskConflictKind.invalidTarget => l10n.errorInvalidTarget,
        _ => l10n.errorGeneric,
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _reschedule() async {
    final session = _session!;
    final l10n = AppLocalizations.of(context);
    final today = session.today;
    final date = await showDatePicker(
      context: context,
      firstDate: DateTime(today.year, today.month, today.day),
      lastDate: DateTime(
        today.year,
        today.month,
        today.day,
      ).add(const Duration(days: 6)),
      initialDate: DateTime(today.year, today.month, today.day),
      helpText: l10n.rescheduleTitle,
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: (_occurrence.intendedMinute ?? 18 * 60) ~/ 60,
        minute: (_occurrence.intendedMinute ?? 0) % 60,
      ),
      helpText: l10n.rescheduleChooseTime,
      cancelText: l10n.rescheduleNoTime,
    );
    if (!mounted) return;
    await _apply(
      TaskEventType.rescheduled,
      date: LocalDate.ofWallClock(date),
      minute: time == null ? null : time.hour * 60 + time.minute,
    );
  }

  Future<void> _correct() async {
    final l10n = AppLocalizations.of(context);
    final current = TaskStatus.fromDb(_occurrence.status);
    final options = [
      TaskStatus.done,
      TaskStatus.skipped,
      TaskStatus.cancelled,
    ].where((s) => s != current).toList();
    final choice = await showDialog<TaskStatus>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(l10n.correctTitle),
        children: [
          for (final s in options)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(s),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: AppTheme.spacing),
                child: Text(taskStatusLabel(l10n, s.db)),
              ),
            ),
        ],
      ),
    );
    if (choice != null)
      await _apply(
        TaskEventType.corrected,
        correctionTo: choice,
        closeAfter: false,
      );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final card = widget.card;
    final status = TaskStatus.fromDb(_occurrence.status);
    final session = _session;
    final windowEnded =
        session?.programs?.tasks.windowEnded(
          _occurrence,
          tz.getLocation(_occurrence.timezone),
        ) ??
        false;
    // U06/UX18: a revoked package hides its instructions and cannot start.
    final usable =
        session?.programs?.contentUsable(_occurrence.enrollmentId) ?? true;
    return Scaffold(
      appBar: AppBar(actions: const [SupportButton()]),
      body: ListView(
        padding: const EdgeInsets.all(AppTheme.spacing * 2),
        children: [
          Semantics(
            header: true,
            child: Text(card.title, style: theme.textTheme.headlineSmall),
          ),
          const SizedBox(height: AppTheme.spacing),
          Text(
            '${l10n.exerciseDuration(card.durationMin, card.durationMax)} · '
            '${taskStatusLabel(l10n, _occurrence.status)}',
          ),
          const SizedBox(height: AppTheme.spacing),
          const DraftBadge(),
          const SizedBox(height: AppTheme.spacing * 3),
          if (!usable)
            Semantics(
              liveRegion: true,
              child: Text(
                l10n.contentRevokedNotice,
                style: theme.textTheme.bodyLarge,
              ),
            )
          else ...[
            Text(l10n.exerciseInstruction, style: theme.textTheme.titleSmall),
            const SizedBox(height: AppTheme.spacing / 2),
            Text(card.instruction, style: theme.textTheme.bodyLarge),
            const SizedBox(height: AppTheme.spacing * 2),
            Text(l10n.exerciseArtifact, style: theme.textTheme.titleSmall),
            const SizedBox(height: AppTheme.spacing / 2),
            Text(card.completionArtifact),
          ],
          if (usable &&
              session?.journal != null &&
              (status == TaskStatus.done || status == TaskStatus.inProgress))
            _ArtifactSection(
              session: session!,
              occurrenceId: _occurrence.id,
              hint: card.completionArtifact,
            ),
          const SizedBox(height: AppTheme.spacing * 3),
          Text(l10n.exerciseOptional),
          const SizedBox(height: AppTheme.spacing * 3),
          if (session?.programs != null)
            ..._actions(l10n, status, windowEnded, usable),
        ],
      ),
    );
  }

  List<Widget> _actions(
    AppLocalizations l10n,
    TaskStatus status,
    bool windowEnded,
    bool usable,
  ) {
    Widget gap(Widget w) => Padding(
      padding: const EdgeInsets.only(bottom: AppTheme.spacing),
      child: w,
    );
    final enabled = !_busy;
    if (status.isTerminal) {
      return [
        gap(
          OutlinedButton(
            onPressed: enabled ? _correct : null,
            child: Text(l10n.actionCorrect),
          ),
        ),
      ];
    }
    if (!usable) {
      return [
        gap(
          TextButton(
            onPressed: enabled ? () => _apply(TaskEventType.cancelled) : null,
            child: Text(l10n.actionCancel),
          ),
        ),
      ];
    }
    return [
      if (status == TaskStatus.planned)
        gap(
          OutlinedButton(
            onPressed: enabled
                ? () => _apply(TaskEventType.inProgress, closeAfter: false)
                : null,
            child: Text(l10n.actionStart),
          ),
        ),
      gap(
        FilledButton(
          onPressed: enabled ? () => _apply(TaskEventType.done) : null,
          child: Text(l10n.actionDone),
        ),
      ),
      gap(
        OutlinedButton(
          onPressed: enabled ? () => _apply(TaskEventType.skipped) : null,
          child: Text(l10n.actionSkip),
        ),
      ),
      if (!windowEnded)
        gap(
          OutlinedButton(
            onPressed: enabled ? _reschedule : null,
            child: Text(l10n.actionReschedule),
          ),
        ),
      gap(
        TextButton(
          onPressed: enabled ? () => _apply(TaskEventType.cancelled) : null,
          child: Text(l10n.actionCancel),
        ),
      ),
    ];
  }
}

/// Optional free-text result of a task (doc 22 ART). Stored only as an
/// encrypted journal entry linked to the occurrence, never in task_event.
class _ArtifactSection extends StatelessWidget {
  const _ArtifactSection({
    required this.session,
    required this.occurrenceId,
    required this.hint,
  });

  final AppSession session;
  final String occurrenceId;
  final String hint;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final journal = session.journal!;
    if (!journal.available) {
      return Padding(
        padding: const EdgeInsets.only(top: AppTheme.spacing),
        child: Text(l10n.journalLockedTitle),
      );
    }
    final existing = journal.artifactFor(occurrenceId);
    return Padding(
      padding: const EdgeInsets.only(top: AppTheme.spacing),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (existing?.text != null) ...[
            Text(existing!.text!, key: const Key('artifact-text')),
            const SizedBox(height: AppTheme.spacing / 2),
          ],
          OutlinedButton.icon(
            key: const Key('artifact-edit'),
            icon: const Icon(Icons.edit_note),
            label: Text(
              existing == null ? l10n.artifactAdd : l10n.artifactEdit,
            ),
            onPressed: existing != null && !existing.readable
                ? null
                : () => openJournalEditor(
                    context,
                    session,
                    entry: existing,
                    occurrenceId: occurrenceId,
                    hint: hint,
                  ),
          ),
          Text(
            l10n.artifactOptional,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}
