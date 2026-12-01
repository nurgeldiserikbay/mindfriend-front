import 'package:material_ui/material_ui.dart';

import '../../app/session.dart';
import '../../app/theme.dart';
import '../../core/catalog/catalog.dart';
import '../../core/engine/scheduler.dart';
import '../../data/program_repository.dart';
import '../../l10n/app_localizations.dart';
import '../safety/hold_widgets.dart';
import '../../widgets/confirm_dialog.dart';
import '../../widgets/empty_state.dart';
import 'program_detail_screen.dart';
import 'program_labels.dart';

/// U03 program selection and current program overview (U11 lifecycle
/// actions arrive with S2-02).
class ProgramsScreen extends StatelessWidget {
  const ProgramsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final session = SessionScope.maybeOf(context);
    final repo = session?.programs;
    if (session == null || repo == null) {
      return EmptyState(
        title: l10n.programsEmptyTitle,
        body: l10n.programsEmptyBody,
      );
    }
    final current = repo.currentEnrollment();
    if (current != null)
      return _CurrentProgram(session: session, enrollment: current);
    return _Catalog(session: session, hold: repo.safetyHold);
  }
}

class _Catalog extends StatelessWidget {
  const _Catalog({required this.session, required this.hold});

  final AppSession session;
  final bool hold;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).languageCode;
    return ListView(
      padding: const EdgeInsets.all(AppTheme.spacing * 2),
      children: [
        Semantics(
          header: true,
          child: Text(
            l10n.programsChooseTitle,
            style: theme.textTheme.headlineSmall,
          ),
        ),
        const SizedBox(height: AppTheme.spacing),
        Text(l10n.programsChooseBody),
        if (locale != session.catalog.locale) ...[
          const SizedBox(height: AppTheme.spacing),
          Text(l10n.contentRussianOnly, style: theme.textTheme.bodyMedium),
        ],
        if (hold) ...[
          const SizedBox(height: AppTheme.spacing * 2),
          Card(
            key: const Key('hold-blocks-enroll'),
            child: Padding(
              padding: const EdgeInsets.all(AppTheme.spacing * 2),
              child: Text(l10n.holdBlocksEnroll),
            ),
          ),
          const HoldStatusCard(),
        ],
        const SizedBox(height: AppTheme.spacing * 2),
        for (final program in session.catalog.programs)
          Card(
            child: ListTile(
              title: Text(program.title),
              subtitle: Text(program.metrics),
              trailing: const Icon(Icons.chevron_right),
              enabled: !hold,
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => SessionScope(
                    session: session,
                    child: ProgramDetailScreen(program: program),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _CurrentProgram extends StatelessWidget {
  const _CurrentProgram({required this.session, required this.enrollment});

  final AppSession session;
  final EnrollmentView enrollment;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final repo = session.programs!;
    final program = session.catalog.program(enrollment.programId)!;
    final offered = repo
        .occurrences(enrollment.id)
        .map((o) => o.cardId)
        .toSet();
    final stageDone = program
        .cardsIn(enrollment.stage)
        .every((c) => offered.contains(c.id));
    final active =
        enrollment.state == EnrollmentState.active ||
        enrollment.state == EnrollmentState.maintenance;
    return ListView(
      padding: const EdgeInsets.all(AppTheme.spacing * 2),
      children: [
        if (repo.safetyHold) ...[
          const HoldStatusCard(),
          const SizedBox(height: AppTheme.spacing),
        ],
        Text(l10n.currentProgram, style: theme.textTheme.titleMedium),
        const SizedBox(height: AppTheme.spacing),
        Semantics(
          header: true,
          child: Text(program.title, style: theme.textTheme.headlineSmall),
        ),
        const SizedBox(height: AppTheme.spacing),
        Text(
          '${stateLabel(l10n, enrollment.state)} · ${stageLabel(l10n, enrollment.stage)}',
        ),
        if (enrollment.state == EnrollmentState.baseline) ...[
          const SizedBox(height: AppTheme.spacing),
          Text(
            l10n.baselineDay(
              (session.today.daysSince(enrollment.baselineStartLocalDate!) + 1)
                  .clamp(1, PlanDefaults.baselineDays),
              PlanDefaults.baselineDays,
            ),
          ),
          const SizedBox(height: AppTheme.spacing * 2),
          FilledButton(
            onPressed: () {
              repo.startTasks(enrollment.id);
              session.changed();
            },
            child: Text(l10n.startTasks),
          ),
        ],
        if (active && stageDone) ...[
          const SizedBox(height: AppTheme.spacing * 3),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(AppTheme.spacing * 2),
              child: enrollment.stage.next == null
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.exhaustedTitle,
                          style: theme.textTheme.titleMedium,
                        ),
                        const SizedBox(height: AppTheme.spacing),
                        Text(l10n.exhaustedBody),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.nextStageTitle,
                          style: theme.textTheme.titleMedium,
                        ),
                        const SizedBox(height: AppTheme.spacing),
                        Text(l10n.nextStageBody),
                        const SizedBox(height: AppTheme.spacing * 2),
                        FilledButton(
                          onPressed: () {
                            repo.acceptNextStage(enrollment.id);
                            session.changed();
                          },
                          child: Text(l10n.nextStageAccept),
                        ),
                      ],
                    ),
            ),
          ),
        ],
        const SizedBox(height: AppTheme.spacing * 3),
        _ManageProgram(
          session: session,
          enrollment: enrollment,
          programCardsDone: stageDone && enrollment.stage.next == null,
        ),
        const SizedBox(height: AppTheme.spacing * 3),
        _Section(title: l10n.programGoal, body: program.goal),
        _Section(title: l10n.programStop, body: program.stopConditions),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.body});

  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppTheme.spacing * 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: AppTheme.spacing / 2),
          Text(body),
        ],
      ),
    );
  }
}

/// Exposed for the detail screen.
typedef ProgramSection = _Section;

extension ProgramText on ProgramDef {
  String get summary => '$goal. $metrics.';
}

/// U11 lifecycle: cap, pause/resume, stop, finish, repeat. Every
/// consequential action previews its scope and asks for confirmation.
class _ManageProgram extends StatelessWidget {
  const _ManageProgram({
    required this.session,
    required this.enrollment,
    required this.programCardsDone,
  });

  final AppSession session;
  final EnrollmentView enrollment;
  final bool programCardsDone;

  Future<void> _confirmThen(
    BuildContext context,
    String title,
    String body,
    void Function() action,
  ) async {
    if (!await confirmAction(context, title: title, body: body)) return;
    action();
    session.changed();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final repo = session.programs!;
    final paused = enrollment.state == EnrollmentState.paused;
    final program = session.catalog.program(enrollment.programId)!;
    final offered = {for (final o in repo.occurrences(enrollment.id)) o.cardId};
    Widget gap(Widget w) => Padding(
      padding: const EdgeInsets.only(bottom: AppTheme.spacing),
      child: w,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(l10n.manageTitle, style: theme.textTheme.titleMedium),
        ),
        const SizedBox(height: AppTheme.spacing),
        Text(l10n.dailyCap, style: theme.textTheme.titleSmall),
        const SizedBox(height: AppTheme.spacing / 2),
        SegmentedButton<int>(
          key: const Key('daily-cap'),
          segments: [
            for (var i = 0; i <= PlanDefaults.maxTaskCap; i++)
              ButtonSegment(value: i, label: Text('$i')),
          ],
          selected: {enrollment.taskCap},
          showSelectedIcon: false,
          onSelectionChanged: (value) {
            repo.setTaskCap(enrollment.id, value.single);
            session.changed();
          },
        ),
        const SizedBox(height: AppTheme.spacing / 2),
        Text(l10n.dailyCapHint, style: theme.textTheme.bodyMedium),
        const SizedBox(height: AppTheme.spacing * 2),
        if (programCardsDone && !paused) ...[
          gap(
            OutlinedButton(
              onPressed: () => _pickRepeat(context, program, offered),
              child: Text(l10n.repeatCard),
            ),
          ),
          gap(
            FilledButton(
              onPressed: () => _confirmThen(
                context,
                l10n.completeProgram,
                l10n.completeConfirmBody,
                () => repo.complete(enrollment.id, today: session.today),
              ),
              child: Text(l10n.completeProgram),
            ),
          ),
        ],
        if (paused)
          gap(
            FilledButton(
              onPressed: () async {
                if (repo.safetyHold) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(l10n.holdResumeBlocked)),
                  );
                  return;
                }
                await _confirmThen(
                  context,
                  l10n.resumeProgram,
                  l10n.resumeConfirmBody,
                  () => repo.resume(enrollment.id),
                );
              },
              child: Text(l10n.resumeProgram),
            ),
          )
        else
          gap(
            OutlinedButton(
              onPressed: () => _confirmThen(
                context,
                l10n.pauseProgram,
                l10n.pauseConfirmBody,
                () => repo.pause(enrollment.id, today: session.today),
              ),
              child: Text(l10n.pauseProgram),
            ),
          ),
        gap(
          TextButton(
            onPressed: () => _confirmThen(
              context,
              l10n.stopProgram,
              l10n.stopConfirmBody,
              () => repo.stop(enrollment.id, today: session.today),
            ),
            child: Text(l10n.stopProgram),
          ),
        ),
      ],
    );
  }

  Future<void> _pickRepeat(
    BuildContext context,
    ProgramDef program,
    Set<String> offered,
  ) async {
    final l10n = AppLocalizations.of(context);
    final cardId = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(l10n.repeatCard),
        children: [
          for (final card in program.cards.where((c) => offered.contains(c.id)))
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(card.id),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: AppTheme.spacing),
                child: Text(card.title),
              ),
            ),
        ],
      ),
    );
    if (cardId == null) return;
    final created = session.programs!.repeatCard(cardId, today: session.today);
    if (created == null && context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.repeatRejected)));
    }
    session.changed();
  }
}
