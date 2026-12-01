import 'package:material_ui/material_ui.dart';

import '../../app/session.dart';
import '../../app/theme.dart';
import '../../core/catalog/catalog.dart';
import '../../data/program_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../widgets/draft_badge.dart';
import '../support/support_screen.dart';
import 'programs_screen.dart';

/// U03 detail: goal, method load, limits and stop conditions (FR-04), then
/// U04 baseline choice.
class ProgramDetailScreen extends StatelessWidget {
  const ProgramDetailScreen({super.key, required this.program});

  final ProgramDef program;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(program.title),
        actions: const [SupportButton()],
      ),
      body: ListView(
        padding: const EdgeInsets.all(AppTheme.spacing * 2),
        children: [
          const DraftBadge(),
          const SizedBox(height: AppTheme.spacing * 2),
          ProgramSection(title: l10n.programGoal, body: program.goal),
          ProgramSection(title: l10n.programMetrics, body: program.metrics),
          ProgramSection(title: l10n.programLoad, body: l10n.programLoadValue),
          ProgramSection(title: l10n.programStop, body: program.stopConditions),
          const SizedBox(height: AppTheme.spacing),
          FilledButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => SessionScope(
                  session: SessionScope.maybeOf(context)!,
                  child: BaselineChoiceScreen(program: program),
                ),
              ),
            ),
            child: Text(l10n.programChoose),
          ),
        ],
      ),
    );
  }
}

/// U04 baseline: start observation or skip (BR-04). Missing permission and
/// manual observation entry arrive with S2-03.
class BaselineChoiceScreen extends StatefulWidget {
  const BaselineChoiceScreen({super.key, required this.program});

  final ProgramDef program;

  @override
  State<BaselineChoiceScreen> createState() => _BaselineChoiceScreenState();
}

class _BaselineChoiceScreenState extends State<BaselineChoiceScreen> {
  bool _busy = false;

  void _enroll(bool withBaseline) {
    if (_busy) return;
    setState(() => _busy = true);
    final session = SessionScope.maybeOf(context)!;
    try {
      session.programs!.enroll(
        programId: widget.program.id,
        withBaseline: withBaseline,
        today: session.today,
        timezone: session.timezoneName,
      );
    } on ExistingEnrollment {
      // Raced with another enrollment: show current program, change nothing.
    } on SafetyHoldActive {
      // Hold activated meanwhile; Programs tab explains.
    }
    session.changed();
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.baselineTitle),
        actions: const [SupportButton()],
      ),
      body: ListView(
        padding: const EdgeInsets.all(AppTheme.spacing * 2),
        children: [
          Text(l10n.baselineBody),
          const SizedBox(height: AppTheme.spacing * 3),
          FilledButton(
            onPressed: _busy ? null : () => _enroll(true),
            child: Text(l10n.baselineStart),
          ),
          const SizedBox(height: AppTheme.spacing),
          OutlinedButton(
            onPressed: _busy ? null : () => _enroll(false),
            child: Text(l10n.baselineSkip),
          ),
        ],
      ),
    );
  }
}
