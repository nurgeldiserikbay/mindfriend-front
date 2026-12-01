import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/session.dart';
import '../../app/theme.dart';
import '../../core/time/local_date.dart';
import '../../data/program_repository.dart';
import '../../l10n/app_localizations.dart';
import '../exercise/exercise_screen.dart';
import '../programs/program_labels.dart';
import '../support/support_screen.dart';

/// U07 Calendar: the past week and the coming week, by local date. Moving a
/// task happens from its exercise screen (reschedule keeps its identity).
class CalendarScreen extends StatelessWidget {
  const CalendarScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final session = SessionScope.maybeOf(context)!;
    final repo = session.programs!;
    final enrollment = repo.currentEnrollment();
    final today = session.today;
    final locale = Localizations.localeOf(context).toLanguageTag();
    final days = [for (var i = -7; i <= 7; i++) today.addDays(i)];
    final all = enrollment == null
        ? const <OccurrenceView>[]
        : repo.occurrences(enrollment.id);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.calendar),
        actions: const [SupportButton()],
      ),
      body: ListView(
        padding: const EdgeInsets.all(AppTheme.spacing * 2),
        children: [
          for (final day in days) ...[
            Padding(
              padding: const EdgeInsets.only(
                top: AppTheme.spacing * 2,
                bottom: AppTheme.spacing,
              ),
              child: Semantics(
                header: true,
                child: Text(
                  _label(day, locale),
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: day == today ? FontWeight.bold : null,
                  ),
                ),
              ),
            ),
            ..._tasksFor(
              context,
              session,
              all.where((o) => o.localDate == day).toList(),
              l10n,
            ),
          ],
        ],
      ),
    );
  }

  static String _label(LocalDate day, String locale) =>
      DateFormat.MMMMEEEEd(locale)
          .format(DateTime(day.year, day.month, day.day));

  List<Widget> _tasksFor(
    BuildContext context,
    AppSession session,
    List<OccurrenceView> tasks,
    AppLocalizations l10n,
  ) {
    if (tasks.isEmpty) return [Text(l10n.calendarEmptyDay)];
    final program = session.catalog.program(
      session.programs!.currentEnrollment()!.programId,
    )!;
    return [
      for (final task in tasks)
        Card(
          child: ListTile(
            title: Text(program.card(task.cardId)!.title),
            subtitle: Text(taskStatusLabel(l10n, task.status)),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => SessionScope(
                  session: session,
                  child: ExerciseScreen(
                    card: program.card(task.cardId)!,
                    occurrence: task,
                  ),
                ),
              ),
            ),
          ),
        ),
    ];
  }
}
