import 'package:material_ui/material_ui.dart';

import '../../app/session.dart';
import '../../app/theme.dart';
import '../../core/engine/scheduler.dart';
import '../../data/program_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../widgets/empty_state.dart';
import '../calendar/calendar_screen.dart';
import '../exercise/exercise_screen.dart';
import '../programs/program_labels.dart';
import '../safety/hold_widgets.dart';

/// U05 Today: today's optional tasks. Generation is reconciled when the
/// screen appears and when the app resumes (date may have changed).
class TodayScreen extends StatefulWidget {
  const TodayScreen({super.key});

  @override
  State<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends State<TodayScreen> {
  late final AppLifecycleListener _lifecycle;
  bool _generationScheduled = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _scheduleGeneration);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scheduleGeneration();
  }

  void _scheduleGeneration() {
    if (_generationScheduled) return;
    _generationScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _generationScheduled = false;
      if (!mounted) return;
      final session = SessionScope.maybeOf(context);
      final repo = session?.programs;
      if (session == null || repo == null) return;
      if (repo.generateToday(today: session.today) is NewTask)
        session.changed();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final session = SessionScope.maybeOf(context);
    final repo = session?.programs;
    final enrollment = repo?.currentEnrollment();
    if (session == null || repo == null) {
      return EmptyState(title: l10n.todayEmptyTitle, body: l10n.todayEmptyBody);
    }
    if (holdActive(session)) {
      return ListView(
        padding: const EdgeInsets.all(AppTheme.spacing * 2),
        children: const [HoldStatusCard()],
      );
    }
    if (enrollment == null) {
      return EmptyState(
        title: l10n.todayEmptyTitle,
        body: l10n.todayNoProgramBody,
      );
    }
    if (enrollment.state == EnrollmentState.baseline) {
      return EmptyState(
        title: l10n.todayBaselineTitle,
        body: l10n.todayBaselineBody,
      );
    }
    final tasks = repo.occurrencesOn(session.today);
    final calendarButton = Align(
      alignment: AlignmentDirectional.centerEnd,
      child: TextButton.icon(
        icon: const Icon(Icons.calendar_month_outlined),
        label: Text(l10n.calendar),
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                SessionScope(session: session, child: const CalendarScreen()),
          ),
        ),
      ),
    );
    if (tasks.isEmpty) {
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(AppTheme.spacing),
            child: calendarButton,
          ),
          Expanded(
            child: EmptyState(
              title: l10n.todayEmptyTitle,
              body: l10n.todayEmptyBody,
            ),
          ),
        ],
      );
    }
    return ListView(
      padding: const EdgeInsets.all(AppTheme.spacing * 2),
      children: [
        calendarButton,
        for (final task in tasks) _TaskTile(session: session, task: task),
      ],
    );
  }
}

class _TaskTile extends StatelessWidget {
  const _TaskTile({required this.session, required this.task});

  final AppSession session;
  final OccurrenceView task;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final card = session.catalog
        .program(session.programs!.currentEnrollment()!.programId)!
        .card(task.cardId)!;
    final time = task.intendedMinute == null
        ? l10n.taskUnscheduled
        : MaterialLocalizations.of(context).formatTimeOfDay(
            TimeOfDay(
              hour: task.intendedMinute! ~/ 60,
              minute: task.intendedMinute! % 60,
            ),
            alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
          );
    return Card(
      child: ListTile(
        title: Text(card.title),
        subtitle: Text('$time · ${taskStatusLabel(l10n, task.status)}'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => SessionScope(
              session: session,
              child: ExerciseScreen(card: card, occurrence: task),
            ),
          ),
        ),
      ),
    );
  }
}
