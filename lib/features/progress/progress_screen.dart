import 'package:material_ui/material_ui.dart';

import '../../app/session.dart';
import '../../app/theme.dart';
import '../../core/engine/weekly_review.dart';
import '../../data/review_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../widgets/empty_state.dart';
import '../../app/app.dart';
import '../../data/safety_repository.dart';
import '../journal/journal_screen.dart';
import '../safety/hold_widgets.dart';
import '../support/support_screen.dart';
import 'observation_section.dart';
import 'review_labels.dart';

/// U09 Progress with U08 check-in and U10 weekly review.
/// Missing data is never shown as zero (BR-18, MET-06). Every answer is
/// optional; skipping changes nothing (BR-T07).
class ProgressScreen extends StatelessWidget {
  const ProgressScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final session = SessionScope.maybeOf(context);
    final reviews = session?.reviews;
    final enrollment = session?.programs?.currentEnrollment();
    final journalButton = session?.journal == null
        ? null
        : _JournalEntryPoint(session: session!);
    if (session == null || reviews == null || enrollment == null) {
      final empty = EmptyState(
        title: l10n.progressNoDataTitle,
        body: l10n.progressNoDataBody,
      );
      if (journalButton == null) return empty;
      return Column(
        children: [
          Expanded(child: empty),
          Padding(
            padding: const EdgeInsets.all(AppTheme.spacing * 2),
            child: journalButton,
          ),
        ],
      );
    }
    final today = session.today;
    final summary = reviews.completionFor(enrollment);
    final program = session.catalog.program(enrollment.programId)!;
    final pending = reviews.pendingProposal(enrollment.id);
    final due = reviews.reviewDue(enrollment, today);
    final weekStart = today.addDays(-6);
    return ListView(
      padding: const EdgeInsets.all(AppTheme.spacing * 2),
      children: [
        _Section(
          title: l10n.progressCompletionTitle,
          child: Text(
            summary.rate == null
                ? l10n.progressCompletionNone
                : l10n.progressCompletion(summary.done, summary.ended),
            key: const Key('completion-text'),
          ),
        ),
        _Section(
          title: l10n.checkInTitle,
          child: _CheckInQuestion(
            key: const Key('checkin-program'),
            question: measureQuestion(l10n, program.checkInMeasure),
            value: reviews.latestCheckIn(program.checkInMeasure, today, today),
            onChanged: (v) {
              reviews.recordCheckIn(
                program.checkInMeasure,
                v,
                date: today,
                timezone: enrollment.timezone,
              );
              session.changed();
            },
          ),
        ),
        if (SettingsScope.of(context).safetyQuestion && !holdActive(session))
          _Section(
            title: l10n.safetyQuestionTitle,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.safetyQuestion),
                const SizedBox(height: AppTheme.spacing),
                Wrap(
                  spacing: AppTheme.spacing,
                  children: [
                    OutlinedButton(
                      key: const Key('sig-b-yes'),
                      onPressed: () {
                        session.safety!.activate(
                          operationId: session.safety!.newOperationId(),
                          source: DangerSignal.sigB,
                          today: today,
                        );
                        session.holdChanged();
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const SupportScreen(),
                          ),
                        );
                      },
                      child: Text(l10n.safetyAnswerYes),
                    ),
                  ],
                ),
                Text(
                  l10n.safetyQuestionNoAnswer,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        if (pending != null)
          _ProposalCard(session: session, proposal: pending)
        else if (due)
          _Section(
            title: l10n.reviewTitle,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.reviewIntro),
                const SizedBox(height: AppTheme.spacing),
                for (final measure in weeklyMeasures)
                  _CheckInQuestion(
                    key: Key('checkin-$measure'),
                    question: measureQuestion(l10n, measure),
                    value: reviews.latestCheckIn(measure, weekStart, today),
                    onChanged: (v) {
                      reviews.recordCheckIn(
                        measure,
                        v,
                        date: today,
                        timezone: enrollment.timezone,
                      );
                      session.changed();
                    },
                  ),
                FilledButton(
                  key: const Key('review-propose'),
                  onPressed: () {
                    reviews.createProposal(
                      enrollment,
                      reviews.decide(enrollment, today),
                    );
                    session.changed();
                  },
                  child: Text(l10n.reviewPropose),
                ),
              ],
            ),
          ),
        if (programObservationMetrics[enrollment.programId] case final metric?)
          _Section(
            title: l10n.observationTitle,
            child: ObservationSection(
              session: session,
              enrollment: enrollment,
              metric: metric,
            ),
          ),
        ?journalButton,
      ],
    );
  }
}

class _JournalEntryPoint extends StatelessWidget {
  const _JournalEntryPoint({required this.session});

  final AppSession session;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Card(
      child: ListTile(
        key: const Key('open-journal'),
        leading: const Icon(Icons.book_outlined),
        title: Text(l10n.journalTitle),
        subtitle: Text(l10n.journalEntrySubtitle),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                SessionScope(session: session, child: const JournalScreen()),
          ),
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(AppTheme.spacing * 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(title, style: Theme.of(context).textTheme.titleMedium),
          ),
          const SizedBox(height: AppTheme.spacing),
          child,
        ],
      ),
    ),
  );
}

/// 0–4 scale (doc 52). Unanswered stays unanswered; never defaults to 0.
class _CheckInQuestion extends StatelessWidget {
  const _CheckInQuestion({
    super.key,
    required this.question,
    required this.value,
    required this.onChanged,
  });

  final String question;
  final int? value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppTheme.spacing * 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(question),
          const SizedBox(height: AppTheme.spacing),
          SegmentedButton<int>(
            emptySelectionAllowed: true,
            showSelectedIcon: false,
            segments: [
              for (var i = 0; i <= 4; i++)
                ButtonSegment(value: i, label: Text('$i')),
            ],
            selected: {?value},
            onSelectionChanged: (s) {
              if (s.isNotEmpty) onChanged(s.single);
            },
          ),
          const SizedBox(height: AppTheme.spacing / 2),
          Text(l10n.scaleAnchors, style: Theme.of(context).textTheme.bodySmall),
          if (value == null)
            Text(
              l10n.checkInUnanswered,
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
      ),
    );
  }
}

class _ProposalCard extends StatelessWidget {
  const _ProposalCard({required this.session, required this.proposal});

  final AppSession session;
  final ProposalView proposal;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final reviews = session.reviews!;
    final changesPlan = proposal.patch.action != ProposalAction.keep;
    return _Section(
      title: l10n.proposalTitle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            proposalText(l10n, proposal.patch),
            key: const Key('proposal-text'),
          ),
          const SizedBox(height: AppTheme.spacing),
          for (final r in proposal.reasons)
            Text(
              reasonText(l10n, r),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          const SizedBox(height: AppTheme.spacing),
          Wrap(
            spacing: AppTheme.spacing,
            runSpacing: AppTheme.spacing,
            children: [
              FilledButton(
                key: const Key('proposal-accept'),
                onPressed: () => _accept(context),
                child: Text(
                  changesPlan ? l10n.proposalAccept : l10n.proposalOk,
                ),
              ),
              if (changesPlan)
                OutlinedButton(
                  key: const Key('proposal-reject'),
                  onPressed: () {
                    reviews.reject(proposal.id);
                    session.changed();
                  },
                  child: Text(l10n.proposalReject),
                ),
            ],
          ),
        ],
      ),
    );
  }

  void _accept(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    try {
      session.reviews!.accept(proposal.id, today: session.today);
    } on StaleProposal catch (e) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            e.reason == 'hold' ? l10n.proposalHold : l10n.proposalStale,
          ),
        ),
      );
    }
    session.changed();
  }
}
