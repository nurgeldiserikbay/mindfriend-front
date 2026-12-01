import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/session.dart';
import '../../app/theme.dart';
import '../../core/engine/progress.dart';
import '../../data/program_repository.dart';
import '../../l10n/app_localizations.dart';

/// Manual daily observation (doc 52) and its baseline comparison.
/// "Don't know" stores missing coverage, never zero (OBS-10, MET-06).
class ObservationSection extends StatefulWidget {
  const ObservationSection({
    super.key,
    required this.session,
    required this.enrollment,
    required this.metric,
  });

  final AppSession session;
  final EnrollmentView enrollment;
  final String metric;

  @override
  State<ObservationSection> createState() => _ObservationSectionState();
}

class _ObservationSectionState extends State<ObservationSection> {
  final _value = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
  }

  void _save(double? value) {
    final l10n = AppLocalizations.of(context);
    final session = widget.session;
    try {
      session.reviews!.recordObservation(
        widget.metric,
        value,
        date: session.today,
        timezone: widget.enrollment.timezone,
      );
    } on RangeError {
      setState(() => _error = l10n.observationInvalid);
      return;
    }
    setState(() => _error = null);
    _value.clear();
    session.changed();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final session = widget.session;
    final today = session.today;
    final todays = session.reviews!.observations(widget.metric, today, today);
    final recorded = todays.isEmpty ? null : todays.single;
    final comparison = session.reviews!.observationComparison(
      widget.enrollment,
      widget.metric,
      today,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(observationQuestion(l10n, widget.metric)),
        if (recorded != null)
          Padding(
            padding: const EdgeInsets.only(top: AppTheme.spacing / 2),
            child: Text(
              recorded.value == null
                  ? l10n.observationRecordedUnknown
                  : l10n.observationRecorded(_fmt(recorded.value!)),
              key: const Key('observation-recorded'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        const SizedBox(height: AppTheme.spacing),
        TextField(
          key: const Key('observation-value'),
          controller: _value,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(
            labelText: l10n.observationValueLabel,
            errorText: _error,
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: AppTheme.spacing),
        Wrap(
          spacing: AppTheme.spacing,
          runSpacing: AppTheme.spacing,
          children: [
            FilledButton(
              key: const Key('observation-save'),
              onPressed: () {
                final v = double.tryParse(_value.text);
                if (v == null) {
                  setState(() => _error = l10n.observationInvalid);
                } else {
                  _save(v);
                }
              },
              child: Text(l10n.observationSave),
            ),
            OutlinedButton(
              key: const Key('observation-unknown'),
              onPressed: () => _save(null),
              child: Text(l10n.observationUnknown),
            ),
          ],
        ),
        const SizedBox(height: AppTheme.spacing),
        Text(
          comparisonText(l10n, comparison),
          key: const Key('observation-comparison'),
        ),
      ],
    );
  }
}

String _fmt(double v) =>
    v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

String observationQuestion(AppLocalizations l10n, String metric) =>
    switch (metric) {
      'screen_minutes' => l10n.obsScreenMinutes,
      'tasks_started' => l10n.obsTasksStarted,
      'focus_intervals' => l10n.obsFocusIntervals,
      'routine_events' => l10n.obsRoutineEvents,
      _ => metric,
    };

String comparisonText(AppLocalizations l10n, Comparison? c) => switch (c) {
  null => l10n.comparisonNoBaseline,
  IncomparableSeries() => l10n.comparisonIncomparable,
  InsufficientData(:final baseline, :final current) =>
    l10n.comparisonInsufficient(
      baseline.fullDays,
      current.fullDays,
      minFullDaysForComparison,
    ),
  Compared(:final baseline, :final current, :final percentChange) =>
    percentChange == null
        ? l10n.comparisonAbsolute(_fmt(current.mean!), _fmt(baseline.mean!))
        : l10n.comparisonPercent(
            _fmt(current.mean!),
            _fmt(baseline.mean!),
            '${percentChange > 0 ? '+' : ''}${percentChange.round()}',
          ),
};
