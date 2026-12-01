import 'package:material_ui/material_ui.dart';

import '../../app/theme.dart';
import '../../l10n/app_localizations.dart';
import '../support/support_screen.dart';

enum _Step { welcome, eligibility, underage }

/// U01 Welcome → U02 Eligibility. No network, no account (UX19).
/// U03/U04 (program and baseline) follow in the Programs tab once the
/// catalog exists (S2-01).
class OnboardingFlow extends StatefulWidget {
  const OnboardingFlow({super.key, required this.onAdultConfirmed});

  final Future<void> Function() onAdultConfirmed;

  @override
  State<OnboardingFlow> createState() => _OnboardingFlowState();
}

class _OnboardingFlowState extends State<OnboardingFlow> {
  _Step _step = _Step.welcome;
  bool _adult = false;
  bool _scope = false;
  bool _busy = false;

  void _go(_Step step) => setState(() => _step = step);

  Future<void> _confirm() async {
    if (_busy) return; // duplicate taps (doc 30)
    setState(() => _busy = true);
    try {
      await widget.onAdultConfirmed();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return PopScope(
      canPop: _step == _Step.welcome,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _go(_step == _Step.underage ? _Step.eligibility : _Step.welcome);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          leading: _step == _Step.welcome
              ? null
              : BackButton(
                  onPressed: () => _go(
                    _step == _Step.underage ? _Step.eligibility : _Step.welcome,
                  ),
                ),
          actions: const [SupportButton()],
        ),
        body: SafeArea(
          child: switch (_step) {
            _Step.welcome => _Page(
              key: const Key('u01'),
              title: l10n.welcomeTitle,
              content: [
                Text(l10n.welcomeBody),
                const SizedBox(height: AppTheme.spacing * 2),
                Text(l10n.welcomeNotTreatment),
              ],
              actions: [
                FilledButton(
                  onPressed: () => _go(_Step.eligibility),
                  child: Text(l10n.welcomeContinueLocal),
                ),
              ],
            ),
            _Step.eligibility => _Page(
              key: const Key('u02'),
              title: l10n.eligibilityTitle,
              content: [
                CheckboxListTile(
                  value: _adult,
                  onChanged: (v) => setState(() => _adult = v ?? false),
                  title: Text(l10n.eligibilityAdult),
                  contentPadding: EdgeInsets.zero,
                ),
                CheckboxListTile(
                  value: _scope,
                  onChanged: (v) => setState(() => _scope = v ?? false),
                  title: Text(l10n.eligibilityScope),
                  contentPadding: EdgeInsets.zero,
                ),
                const SizedBox(height: AppTheme.spacing),
                Text(l10n.eligibilityNoBirthDate),
              ],
              actions: [
                FilledButton(
                  onPressed: _adult && _scope && !_busy ? _confirm : null,
                  child: Text(l10n.eligibilityContinue),
                ),
                TextButton(
                  onPressed: () => _go(_Step.underage),
                  child: Text(l10n.eligibilityUnderage),
                ),
              ],
            ),
            _Step.underage => _Page(
              key: const Key('u02-underage'),
              title: l10n.underageTitle,
              content: [Text(l10n.underageBody)],
              actions: [
                OutlinedButton(
                  onPressed: () => _go(_Step.eligibility),
                  child: Text(l10n.back),
                ),
              ],
            ),
          },
        ),
      ),
    );
  }
}

class _Page extends StatelessWidget {
  const _Page({
    super.key,
    required this.title,
    required this.content,
    required this.actions,
  });

  final String title;
  final List<Widget> content;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(AppTheme.spacing * 3),
      children: [
        Semantics(
          header: true,
          child: Text(title, style: Theme.of(context).textTheme.headlineSmall),
        ),
        const SizedBox(height: AppTheme.spacing * 3),
        ...content,
        const SizedBox(height: AppTheme.spacing * 4),
        for (final action in actions)
          Padding(
            padding: const EdgeInsets.only(bottom: AppTheme.spacing),
            child: action,
          ),
      ],
    );
  }
}
