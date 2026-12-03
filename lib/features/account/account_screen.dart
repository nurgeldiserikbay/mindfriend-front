import 'package:material_ui/material_ui.dart';

import '../../app/session.dart';
import '../../app/theme.dart';
import '../../cloud/cloud_api.dart';
import '../../cloud/cloud_auth.dart';
import '../../cloud/guest_import.dart';
import '../../cloud/sync_engine.dart';
import '../../data/workspace/workspace_registry.dart';
import '../../l10n/app_localizations.dart';
import 'cloud_data_section.dart';
import 'journal_sync_section.dart';

/// U18 Account: e-mail code sign-in, explicit terms for a new account
/// (UX28), sign-out with a separate local retention choice (doc 27).
/// Shown only in builds with a cloud address.
class AccountScreen extends StatelessWidget {
  const AccountScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final session = SessionScope.maybeOf(context)!;
    final isAccount = session.workspaceKind == 'account';
    final signedIn = session.cloud != null && !session.cloud!.signedOut;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.accountTitle)),
      body: ListView(
        padding: const EdgeInsets.all(AppTheme.spacing),
        children: [
          if (!isAccount) ...[
            Text(l10n.accountIntro),
            const SizedBox(height: AppTheme.spacing),
            SignInFlow(auth: CloudAuth(session.cloudApi!)),
          ] else if (signedIn) ...[
            Text(l10n.accountSignedIn),
            const SizedBox(height: AppTheme.spacing),
            const SyncSection(),
            const JournalSyncSection(),
            const GuestImportSection(),
            const Divider(height: AppTheme.spacing * 3),
            const CloudDataSection(),
            const Divider(height: AppTheme.spacing * 3),
            OutlinedButton(
              key: const Key('account-sign-out'),
              onPressed: () => _signOut(context, session),
              child: Text(l10n.accountSignOut),
            ),
          ] else ...[
            Text(l10n.accountSignedOut),
            const SizedBox(height: AppTheme.spacing),
            SignInFlow(auth: CloudAuth(session.cloudApi!)),
          ],
          const SizedBox(height: AppTheme.spacing),
          _OtherWorkspaces(session: session),
        ],
      ),
    );
  }

  Future<void> _signOut(BuildContext context, AppSession session) async {
    final l10n = AppLocalizations.of(context);
    final choice = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.accountSignOutTitle),
        content: Text(l10n.accountSignOutBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          TextButton(
            key: const Key('sign-out-delete'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.accountSignOutDelete),
          ),
          FilledButton(
            key: const Key('sign-out-keep'),
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.accountSignOutKeep),
          ),
        ],
      ),
    );
    if (choice == null) return;
    await session.signOut(deleteLocalCopy: choice);
    if (context.mounted) Navigator.of(context).pop();
  }
}

class _OtherWorkspaces extends StatelessWidget {
  const _OtherWorkspaces({required this.session});

  final AppSession session;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return FutureBuilder<RegistryState>(
      future: session.manager.registry.load(),
      builder: (context, snap) {
        final state = snap.data;
        if (state == null) return const SizedBox.shrink();
        final current = session.database?.workspaceId;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final w in state.workspaces)
              if (w.id != current)
                TextButton(
                  key: Key('open-workspace-${w.kind}'),
                  onPressed: () async {
                    await session.switchWorkspace(w.id);
                    if (context.mounted) Navigator.of(context).pop();
                  },
                  child: Text(
                    w.kind == 'guest'
                        ? l10n.accountOpenGuest
                        : l10n.accountOpenAccount,
                  ),
                ),
          ],
        );
      },
    );
  }
}

/// E-mail → code → (terms) → signed in. Each step keeps its idempotency
/// key until its input changes, so a retry after a lost response is exact.
class SignInFlow extends StatefulWidget {
  const SignInFlow({super.key, required this.auth});

  final CloudAuth auth;

  @override
  State<SignInFlow> createState() => _SignInFlowState();
}

class _SignInFlowState extends State<SignInFlow> {
  final _email = TextEditingController();
  final _code = TextEditingController();
  String? _challengeId;
  TermsRequired? _terms;
  bool _accepted = false;
  bool _busy = false;
  String? _error;
  String? _challengeKey;
  String? _verifyKey;
  String? _enrollKey;

  @override
  void dispose() {
    _email.dispose();
    _code.dispose();
    super.dispose();
  }

  String _describe(AppLocalizations l10n, Object e) {
    if (e is CloudError) {
      if (e.isNetwork) return l10n.cloudErrorOffline;
      if (e.status == 401 || e.code == 'invalid_or_expired') {
        return l10n.cloudErrorCode;
      }
      if (e.status == 429) return l10n.cloudErrorThrottled;
    }
    return l10n.cloudErrorGeneric;
  }

  Future<void> _run(Future<void> Function() step) async {
    final l10n = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await step();
    } catch (e) {
      if (mounted) setState(() => _error = _describe(l10n, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _requestCode() => _run(() async {
    final session = SessionScope.maybeOf(context)!;
    final key = _challengeKey ??= CloudApi.newKey();
    final id = await widget.auth.requestCode(
      email: _email.text,
      deviceId: await session.credentials!.deviceId(),
      idempotencyKey: key,
    );
    _challengeKey = null;
    _verifyKey = null;
    _code.clear();
    setState(() => _challengeId = id);
  });

  Future<void> _verify() => _run(() async {
    final session = SessionScope.maybeOf(context)!;
    final navigator = Navigator.of(context);
    final key = _verifyKey ??= CloudApi.newKey();
    final outcome = await widget.auth.verify(
      challengeId: _challengeId!,
      code: _code.text,
      deviceId: await session.credentials!.deviceId(),
      idempotencyKey: key,
    );
    switch (outcome) {
      case SignedIn(:final grant):
        await session.completeSignIn(grant);
        if (mounted) navigator.pop();
      case TermsRequired():
        setState(() => _terms = outcome);
    }
  });

  Future<void> _enroll() => _run(() async {
    final session = SessionScope.maybeOf(context)!;
    final navigator = Navigator.of(context);
    final key = _enrollKey ??= CloudApi.newKey();
    final grant = await widget.auth.acceptTerms(
      terms: _terms!,
      deviceId: await session.credentials!.deviceId(),
      idempotencyKey: key,
    );
    await session.completeSignIn(grant);
    if (mounted) navigator.pop();
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final children = <Widget>[];
    final terms = _terms;
    if (terms != null) {
      children.addAll([
        Text(
          l10n.accountTermsTitle,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        Text(l10n.accountTermsBody),
        CheckboxListTile(
          key: const Key('terms-accept'),
          value: _accepted,
          onChanged: (v) => setState(() => _accepted = v ?? false),
          title: Text(l10n.accountTermsAccept(terms.termsVersion)),
        ),
        FilledButton(
          key: const Key('account-create'),
          onPressed: _busy || !_accepted ? null : _enroll,
          child: Text(l10n.accountCreate),
        ),
        TextButton(
          key: const Key('account-decline'),
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.accountDecline),
        ),
      ]);
    } else {
      children.addAll([
        TextField(
          key: const Key('account-email'),
          controller: _email,
          keyboardType: TextInputType.emailAddress,
          autofillHints: const [AutofillHints.email],
          decoration: InputDecoration(labelText: l10n.accountEmail),
          onChanged: (_) {
            _challengeKey = null;
            setState(() => _challengeId = null);
          },
        ),
        const SizedBox(height: 8),
        if (_challengeId == null)
          FilledButton(
            key: const Key('account-send-code'),
            onPressed: _busy || !_email.text.contains('@')
                ? null
                : _requestCode,
            child: Text(l10n.accountSendCode),
          )
        else ...[
          Text(l10n.accountCodeSent),
          TextField(
            key: const Key('account-code'),
            controller: _code,
            keyboardType: TextInputType.number,
            autofillHints: const [AutofillHints.oneTimeCode],
            maxLength: 6,
            decoration: InputDecoration(labelText: l10n.accountCode),
            onChanged: (_) {
              _verifyKey = null;
              setState(() {});
            },
          ),
          FilledButton(
            key: const Key('account-verify'),
            onPressed: _busy || _code.text.length != 6 ? null : _verify,
            child: Text(l10n.accountVerify),
          ),
          TextButton(
            key: const Key('account-resend'),
            onPressed: _busy ? null : _requestCode,
            child: Text(l10n.accountResend),
          ),
        ],
      ]);
    }
    if (_error != null) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            _error!,
            key: const Key('account-error'),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}

/// Sync consent, manual sync and conflict choices (doc 46).
class SyncSection extends StatefulWidget {
  const SyncSection({super.key});

  @override
  State<SyncSection> createState() => _SyncSectionState();
}

class _SyncSectionState extends State<SyncSection> {
  bool _busy = false;
  String? _consentKey;
  bool? _consentKeyFor;
  String? _message;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final session = SessionScope.maybeOf(context)!;
    final consents = session.consents;
    final engine = session.syncEngine;
    if (consents == null || engine == null) return const SizedBox.shrink();
    final on = consents.granted(CloudPurpose.sync);
    final conflicts = engine.conflicts();
    final last = session.lastSync;
    String? status = _message;
    if (session.syncError != null) {
      status = session.syncError == 'network'
          ? l10n.cloudErrorOffline
          : l10n.cloudErrorGeneric;
    } else if (status == null && last != null) {
      status = l10n.syncDone(last.sent, last.received);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.syncTitle, style: Theme.of(context).textTheme.titleMedium),
        SwitchListTile(
          key: const Key('sync-consent'),
          value: on,
          onChanged: _busy ? null : (v) => _setConsent(session, v),
          title: Text(l10n.syncConsent),
          subtitle: Text(l10n.syncConsentHint),
        ),
        if (on)
          OutlinedButton(
            key: const Key('sync-now'),
            onPressed: session.syncing || _busy
                ? null
                : () async {
                    setState(() => _message = null);
                    await session.syncNow();
                  },
            child: Text(l10n.syncNow),
          ),
        if (status != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(status, key: const Key('sync-status')),
          ),
        if (conflicts.isNotEmpty) ...[
          const SizedBox(height: AppTheme.spacing),
          Text(
            l10n.syncConflictsTitle,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          for (final c in conflicts)
            Card(
              key: Key('conflict-${c.entityId}'),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(l10n.syncConflictBody),
                    Wrap(
                      spacing: 8,
                      children: [
                        TextButton(
                          key: Key('keep-mine-${c.entityId}'),
                          onPressed: () {
                            engine.keepMine(c.operationId);
                            setState(() {});
                          },
                          child: Text(l10n.syncKeepMine),
                        ),
                        if (c.remote != null)
                          TextButton(
                            key: Key('use-cloud-${c.entityId}'),
                            onPressed: () {
                              engine.useCloud(c.operationId);
                              session.changed();
                            },
                            child: Text(l10n.syncUseCloud),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
        ],
      ],
    );
  }

  Future<void> _setConsent(AppSession session, bool grant) async {
    final l10n = AppLocalizations.of(context);
    final consents = session.consents!;
    var includeExisting = false;
    final existing = grant ? consents.pendingExisting() : 0;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          title: Text(grant ? l10n.syncGrantTitle : l10n.syncRevokeTitle),
          content: grant
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(l10n.syncConsentHint),
                    if (existing > 0)
                      CheckboxListTile(
                        key: const Key('sync-include-existing'),
                        value: includeExisting,
                        onChanged: (v) =>
                            setDialog(() => includeExisting = v ?? false),
                        title: Text(l10n.syncIncludeExisting(existing)),
                      ),
                  ],
                )
              : Text(l10n.syncRevokeBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
            ),
            FilledButton(
              key: const Key('sync-consent-confirm'),
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(MaterialLocalizations.of(context).okButtonLabel),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    // One key per intent; a different decision is a different intent.
    if (_consentKeyFor != grant) _consentKey = null;
    _consentKeyFor = grant;
    final key = _consentKey ??= CloudApi.newKey();
    try {
      await consents.set(
        CloudPurpose.sync,
        grant: grant,
        policyVersion: session.cloudApi!.config.privacyVersion,
        idempotencyKey: key,
        includeExisting: includeExisting,
      );
      _consentKey = null;
      if (grant) await session.syncNow();
    } on CloudError catch (e) {
      // Not recorded locally: the server did not acknowledge it.
      _message = e.isNetwork ? l10n.cloudErrorOffline : l10n.cloudErrorGeneric;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

/// U19: explicit, per-category import of guest entries into the account.
class GuestImportSection extends StatefulWidget {
  const GuestImportSection({super.key});

  @override
  State<GuestImportSection> createState() => _GuestImportSectionState();
}

class _GuestImportSectionState extends State<GuestImportSection> {
  Future<GuestImportSelection?>? _selection;
  bool _busy = false;
  String? _message;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final session = SessionScope.maybeOf(context)!;
    if (session.consents?.granted(CloudPurpose.sync) != true) {
      return const SizedBox.shrink();
    }
    _selection ??= session.guestImportSelection();
    return FutureBuilder<GuestImportSelection?>(
      future: _selection,
      builder: (context, snap) {
        final sel = snap.data;
        if (sel == null || (sel.isEmpty && _message == null)) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.only(top: AppTheme.spacing),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.importTitle,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              Text(l10n.importHint),
              if (!sel.isEmpty)
                OutlinedButton(
                  key: const Key('import-open'),
                  onPressed: _busy ? null : () => _choose(session, sel),
                  child: Text(l10n.importOpen),
                ),
              if (_message != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_message!, key: const Key('import-status')),
                ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _choose(AppSession session, GuestImportSelection sel) async {
    final l10n = AppLocalizations.of(context);
    final picked = <String>{};
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) {
          Widget option(String category, String label) => CheckboxListTile(
            key: Key('import-$category'),
            value: picked.contains(category),
            onChanged: sel.count(category) == 0
                ? null
                : (v) => setDialog(
                    () => v == true
                        ? picked.add(category)
                        : picked.remove(category),
                  ),
            title: Text(label),
          );
          return AlertDialog(
            title: Text(l10n.importTitle),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                option(
                  ImportCategory.observations,
                  l10n.importObservations(
                    sel.count(ImportCategory.observations),
                  ),
                ),
                option(
                  ImportCategory.checkIns,
                  l10n.importCheckIns(sel.count(ImportCategory.checkIns)),
                ),
                Text(l10n.importNotIncluded),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: Text(
                  MaterialLocalizations.of(context).cancelButtonLabel,
                ),
              ),
              FilledButton(
                key: const Key('import-confirm'),
                onPressed: picked.isEmpty
                    ? null
                    : () => Navigator.of(context).pop(true),
                child: Text(l10n.importConfirm),
              ),
            ],
          );
        },
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    String message;
    try {
      final n = await session.importGuest(picked);
      message = l10n.importDone(n);
    } on CloudError catch (e) {
      message = e.isNetwork ? l10n.cloudErrorOffline : l10n.cloudErrorGeneric;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _message = message;
      _selection = session.guestImportSelection();
    });
  }
}
