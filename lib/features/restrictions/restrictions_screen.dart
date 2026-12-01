import 'package:material_ui/material_ui.dart';

import '../../app/session.dart';
import '../../app/theme.dart';
import '../../core/restrictions/restriction_rules.dart';
import '../../data/restriction_repository.dart';
import '../../l10n/app_localizations.dart';

String scopeLabel(AppLocalizations l10n, RestrictionScope s) => switch (s) {
  RestrictionScope.socialMedia => l10n.scopeSocialMedia,
  RestrictionScope.shortVideo => l10n.scopeShortVideo,
  RestrictionScope.games => l10n.scopeGames,
  RestrictionScope.phoneFree => l10n.scopePhoneFree,
};

String ruleStateLabel(AppLocalizations l10n, RuleState s) => switch (s) {
  RuleState.authorized => l10n.ruleStateAuthorized,
  RuleState.ended => l10n.ruleStateEnded,
  RuleState.disabled => l10n.ruleStateDisabled,
  RuleState.revoked => l10n.ruleStateDisabled,
  RuleState.failedOpen => l10n.ruleStateDisabled,
};

String _hm(int minute) =>
    '${(minute ~/ 60).toString().padLeft(2, '0')}:${(minute % 60).toString().padLeft(2, '0')}';

String _weekday(BuildContext context, int weekday) =>
    _weekdayNames(Localizations.localeOf(context).languageCode)[weekday - 1];

List<String> _weekdayNames(String locale) => switch (locale) {
  'kk' => const ['Дс', 'Сс', 'Ср', 'Бс', 'Жм', 'Сб', 'Жс'],
  'en' => const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'],
  _ => const ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'],
};

/// Global emergency off (UX24): one tap, no confirmation, works offline.
class DisableAllButton extends StatelessWidget {
  const DisableAllButton({super.key, required this.session});

  final AppSession session;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return OutlinedButton.icon(
      key: const Key('disable-all'),
      icon: const Icon(Icons.power_settings_new),
      onPressed: () {
        session.restrictions!.disableAll();
        session.changed();
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l10n.disableAllDone)));
      },
      label: Text(l10n.disableAll),
    );
  }
}

/// U12 Restrictions, reminder mode only (doc 25). Nothing here watches
/// other apps: the rule only schedules a local notification at the start
/// (and optionally the end) of each window.
class RestrictionsScreen extends StatelessWidget {
  const RestrictionsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final session = SessionScope.maybeOf(context)!;
    final repo = session.restrictions!;
    final rules = repo.rules();
    final hold = session.programs?.safetyHold ?? false;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.restrictionsTitle)),
      body: ListView(
        padding: const EdgeInsets.all(AppTheme.spacing * 2),
        children: [
          Text(l10n.restrictionsIntro),
          const SizedBox(height: AppTheme.spacing),
          Text(
            l10n.restrictionsCapability,
            key: const Key('restrictions-capability'),
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: AppTheme.spacing * 2),
          if (rules.any((r) => r.snapshot.state == RuleState.authorized)) ...[
            DisableAllButton(session: session),
            const SizedBox(height: AppTheme.spacing * 2),
          ],
          for (final r in rules)
            _RuleCard(
              rule: r,
              session: session,
              timezoneChanged: r.snapshot.timezone != session.timezoneName,
            ),
          const SizedBox(height: AppTheme.spacing * 2),
          if (hold)
            Text(l10n.restrictionsHold, key: const Key('restrictions-hold'))
          else
            FilledButton(
              key: const Key('restriction-new'),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => SessionScope(
                    session: session,
                    child: const RestrictionEditorScreen(),
                  ),
                ),
              ),
              child: Text(l10n.restrictionNew),
            ),
        ],
      ),
    );
  }
}

class _RuleCard extends StatelessWidget {
  const _RuleCard({
    required this.rule,
    required this.session,
    required this.timezoneChanged,
  });

  final RuleView rule;
  final AppSession session;
  final bool timezoneChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final s = rule.snapshot;
    final active = s.state == RuleState.authorized;
    final until = DateTime.fromMillisecondsSinceEpoch(s.expiresAt).toLocal();
    final hold = session.programs?.safetyHold ?? false;
    return Card(
      key: Key('rule-${rule.id}'),
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spacing * 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              scopeLabel(l10n, rule.scope),
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: AppTheme.spacing / 2),
            for (final w in s.windows)
              Text(
                '${_weekday(context, w.weekday)} ${_hm(w.start)}–${_hm(w.end)}',
              ),
            const SizedBox(height: AppTheme.spacing / 2),
            Text(
              active
                  ? l10n.ruleUntil(
                      MaterialLocalizations.of(context).formatShortDate(until),
                    )
                  : ruleStateLabel(l10n, s.state),
            ),
            if (active && timezoneChanged) ...[
              const SizedBox(height: AppTheme.spacing / 2),
              Text(l10n.ruleTimezoneChanged, key: const Key('rule-tz-changed')),
            ],
            const SizedBox(height: AppTheme.spacing),
            Wrap(
              spacing: AppTheme.spacing,
              children: [
                if (active)
                  TextButton(
                    key: Key('rule-disable-${rule.id}'),
                    onPressed: () {
                      session.restrictions!.disable(rule.id);
                      session.changed();
                    },
                    child: Text(l10n.ruleDisable),
                  ),
                if (!hold && (!active || timezoneChanged))
                  TextButton(
                    key: Key('rule-renew-${rule.id}'),
                    onPressed: () async {
                      final ok = await _confirmPreview(
                        context,
                        rule.scope,
                        s.windows,
                        s.endReminder,
                      );
                      if (!ok) return;
                      session.restrictions!.renew(
                        rule.id,
                        timezone: session.timezoneName,
                      );
                      session.changed();
                    },
                    child: Text(l10n.ruleRenew),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Preview shows the exact scope before any authorization (doc 25 preview).
Future<bool> _confirmPreview(
  BuildContext context,
  RestrictionScope scope,
  List<RuleWindow> windows,
  bool endReminder,
) async {
  final l10n = AppLocalizations.of(context);
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(l10n.rulePreviewTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(scopeLabel(l10n, scope)),
            for (final w in windows)
              Text(
                '${_weekday(context, w.weekday)} ${_hm(w.start)}–${_hm(w.end)}',
              ),
            const SizedBox(height: AppTheme.spacing),
            Text(
              endReminder ? l10n.rulePreviewStartEnd : l10n.rulePreviewStart,
            ),
            const SizedBox(height: AppTheme.spacing),
            Text(l10n.rulePreviewTerms),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const Key('rule-authorize'),
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(l10n.ruleAuthorize),
        ),
      ],
    ),
  );
  return result ?? false;
}

class RestrictionEditorScreen extends StatefulWidget {
  const RestrictionEditorScreen({super.key});

  @override
  State<RestrictionEditorScreen> createState() =>
      _RestrictionEditorScreenState();
}

class _RestrictionEditorScreenState extends State<RestrictionEditorScreen> {
  RestrictionScope _scope = RestrictionScope.socialMedia;
  final Set<int> _days = {1, 2, 3, 4, 5};
  TimeOfDay _start = const TimeOfDay(hour: 21, minute: 0);
  TimeOfDay _end = const TimeOfDay(hour: 23, minute: 0);
  bool _endReminder = false;

  int _m(TimeOfDay t) => t.hour * 60 + t.minute;

  List<RuleWindow> get _windows => [
    for (final d in _days.toList()..sort())
      RuleWindow(weekday: d, start: _m(_start), end: _m(_end)),
  ];

  Future<void> _pick(bool start) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: start ? _start : _end,
    );
    if (picked == null) return;
    setState(() => start ? _start = picked : _end = picked);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final session = SessionScope.maybeOf(context)!;
    final valid = _days.isNotEmpty && _m(_start) != _m(_end);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.restrictionNew)),
      body: ListView(
        padding: const EdgeInsets.all(AppTheme.spacing * 2),
        children: [
          Text(l10n.ruleScopeLabel, style: theme.textTheme.titleSmall),
          RadioGroup<RestrictionScope>(
            groupValue: _scope,
            onChanged: (v) => setState(() => _scope = v!),
            child: Column(
              children: [
                for (final s in RestrictionScope.values)
                  RadioListTile<RestrictionScope>(
                    key: Key('scope-${s.name}'),
                    value: s,
                    title: Text(scopeLabel(l10n, s)),
                  ),
              ],
            ),
          ),
          const SizedBox(height: AppTheme.spacing),
          Text(l10n.ruleDaysLabel, style: theme.textTheme.titleSmall),
          Wrap(
            spacing: AppTheme.spacing / 2,
            children: [
              for (var d = 1; d <= 7; d++)
                FilterChip(
                  key: Key('day-$d'),
                  label: Text(_weekday(context, d)),
                  selected: _days.contains(d),
                  onSelected: (on) =>
                      setState(() => on ? _days.add(d) : _days.remove(d)),
                ),
            ],
          ),
          const SizedBox(height: AppTheme.spacing),
          ListTile(
            key: const Key('rule-start'),
            title: Text(l10n.ruleStart),
            trailing: Text(_hm(_m(_start))),
            onTap: () => _pick(true),
          ),
          ListTile(
            key: const Key('rule-end'),
            title: Text(l10n.ruleEnd),
            trailing: Text(_hm(_m(_end))),
            onTap: () => _pick(false),
          ),
          if (_m(_end) < _m(_start))
            Text(l10n.ruleCrossesMidnight, style: theme.textTheme.bodyMedium),
          SwitchListTile(
            key: const Key('rule-end-reminder'),
            value: _endReminder,
            title: Text(l10n.ruleEndReminder),
            onChanged: (v) => setState(() => _endReminder = v),
          ),
          const SizedBox(height: AppTheme.spacing * 2),
          FilledButton(
            key: const Key('rule-preview'),
            onPressed: !valid
                ? null
                : () async {
                    final ok = await _confirmPreview(
                      context,
                      _scope,
                      _windows,
                      _endReminder,
                    );
                    if (!ok || !context.mounted) return;
                    // R02/R16: the OS prompt follows the user's own tap;
                    // a refusal leaves the rule off.
                    if (!await session.reminderPlatform.requestPermission()) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(l10n.remindersPermissionDenied),
                          ),
                        );
                      }
                      return;
                    }
                    if (!context.mounted) return;
                    session.restrictions!.authorize(
                      scope: _scope,
                      windows: _windows,
                      endReminder: _endReminder,
                      timezone: session.timezoneName,
                    );
                    session.changed();
                    Navigator.of(context).pop();
                  },
            child: Text(l10n.rulePreview),
          ),
        ],
      ),
    );
  }
}
