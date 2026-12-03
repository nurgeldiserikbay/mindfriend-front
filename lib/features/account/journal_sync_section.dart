import 'package:material_ui/material_ui.dart';

import '../../app/session.dart';
import '../../app/theme.dart';
import '../../cloud/cloud_api.dart';
import '../../cloud/journal_key.dart';
import '../../cloud/journal_sync.dart';
import '../../cloud/sync_engine.dart';
import '../../l10n/app_localizations.dart';

/// ADR-29 journal sync: separate diary_sync consent and the passphrase that
/// wraps the account journal key. Shown only when sync itself is on.
class JournalSyncSection extends StatefulWidget {
  const JournalSyncSection({super.key});

  @override
  State<JournalSyncSection> createState() => _JournalSyncSectionState();
}

class _JournalSyncSectionState extends State<JournalSyncSection> {
  bool _busy = false;
  String? _message;
  Future<JournalKeyState>? _state;
  String? _consentKey;
  bool? _consentKeyFor;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final session = SessionScope.maybeOf(context)!;
    final consents = session.consents;
    final keys = session.journalKeys;
    final engine = session.syncEngine;
    if (consents == null || keys == null || engine == null) {
      return const SizedBox.shrink();
    }
    if (!consents.granted(CloudPurpose.sync)) return const SizedBox.shrink();
    final on = consents.granted(CloudPurpose.diarySync);
    if (on) _state ??= keys.state();
    final waiting = engine.journalSync.waiting;
    return Padding(
      padding: const EdgeInsets.only(top: AppTheme.spacing),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.diaryTitle, style: Theme.of(context).textTheme.titleMedium),
          Text(l10n.diaryHint),
          SwitchListTile(
            key: const Key('diary-consent'),
            value: on,
            onChanged: _busy ? null : (v) => _setConsent(session, v),
            title: Text(l10n.diaryConsent),
          ),
          if (on)
            FutureBuilder<JournalKeyState>(
              future: _state,
              builder: (context, snap) {
                if (snap.hasError) {
                  return Text(
                    l10n.cloudErrorGeneric,
                    key: const Key('diary-error'),
                  );
                }
                final state = snap.data;
                if (state == null) return const LinearProgressIndicator();
                return Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: switch (state) {
                    JournalKeyState.none => [
                      FilledButton(
                        key: const Key('diary-set'),
                        onPressed: _busy ? null : () => _create(session),
                        child: Text(l10n.diarySetPassphrase),
                      ),
                    ],
                    JournalKeyState.locked => [
                      Text(l10n.diaryUnlockHint),
                      FilledButton(
                        key: const Key('diary-unlock'),
                        onPressed: _busy ? null : () => _unlock(session),
                        child: Text(l10n.diaryUnlock),
                      ),
                      TextButton(
                        key: const Key('diary-forgot'),
                        onPressed: _busy ? null : () => _reset(session),
                        child: Text(l10n.diaryForgot),
                      ),
                    ],
                    JournalKeyState.ready => [
                      Text(l10n.diaryReady, key: const Key('diary-ready')),
                      OutlinedButton(
                        key: const Key('diary-change'),
                        onPressed: _busy ? null : () => _change(session),
                        child: Text(l10n.diaryChangePassphrase),
                      ),
                      TextButton(
                        key: const Key('diary-forgot'),
                        onPressed: _busy ? null : () => _reset(session),
                        child: Text(l10n.diaryForgot),
                      ),
                    ],
                  },
                );
              },
            ),
          if (on && waiting > 0)
            Text(l10n.diaryWaiting(waiting), key: const Key('diary-waiting')),
          if (on)
            TextButton(
              key: const Key('diary-delete-cloud'),
              onPressed: _busy ? null : () => _deleteCloud(session),
              child: Text(l10n.diaryDeleteCloud),
            ),
          if (_message != null) Text(_message!, key: const Key('diary-status')),
        ],
      ),
    );
  }

  Future<void> _setConsent(AppSession session, bool grant) async {
    final l10n = AppLocalizations.of(context);
    final consents = session.consents!;
    var includeExisting = false;
    final existing = grant ? consents.pendingJournal() : 0;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          title: Text(grant ? l10n.diaryGrantTitle : l10n.diaryRevokeTitle),
          content: grant
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(l10n.diaryHint),
                    if (existing > 0)
                      CheckboxListTile(
                        key: const Key('diary-include-existing'),
                        value: includeExisting,
                        onChanged: (v) =>
                            setDialog(() => includeExisting = v ?? false),
                        title: Text(l10n.diaryIncludeExisting(existing)),
                      ),
                  ],
                )
              : Text(l10n.diaryRevokeBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
            ),
            FilledButton(
              key: const Key('diary-consent-confirm'),
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(MaterialLocalizations.of(context).okButtonLabel),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    if (_consentKeyFor != grant) _consentKey = null;
    _consentKeyFor = grant;
    final key = _consentKey ??= CloudApi.newKey();
    await _run(() async {
      await consents.set(
        CloudPurpose.diarySync,
        grant: grant,
        policyVersion: session.cloudApi!.config.privacyVersion,
        idempotencyKey: key,
        includeExisting: includeExisting,
      );
      _consentKey = null;
      _state = null;
    });
  }

  Future<void> _create(AppSession session) async {
    final pass = await _askNew(AppLocalizations.of(context).diarySetPassphrase);
    if (pass == null) return;
    await _run(() async {
      await session.journalKeys!.create(pass);
      _state = null;
      await session.syncNow();
    });
  }

  Future<void> _change(AppSession session) async {
    final pass = await _askNew(
      AppLocalizations.of(context).diaryChangePassphrase,
    );
    if (pass == null) return;
    await _run(() async {
      await session.journalKeys!.changePassphrase(pass);
      _state = null;
    });
  }

  Future<void> _reset(AppSession session) async {
    final l10n = AppLocalizations.of(context);
    final ok = await _confirm(l10n.diaryResetTitle, l10n.diaryResetBody);
    if (ok != true || !mounted) return;
    final pass = await _askNew(l10n.diaryResetTitle);
    if (pass == null) return;
    await _run(() async {
      final key = await session.journalKeys!.reset(pass);
      JournalSync.requeueOlder(session.database!.db, key.version);
      _state = null;
      await session.syncNow();
    });
  }

  Future<void> _unlock(AppSession session) async {
    final l10n = AppLocalizations.of(context);
    final pass = await _ask(l10n.diaryUnlock, repeat: false);
    if (pass == null) return;
    await _run(() async {
      try {
        final key = await session.journalKeys!.unlock(pass);
        JournalSync.requeueOlder(session.database!.db, key.version);
        _state = null;
        await session.syncNow();
      } on JournalWrongPassphrase {
        _message = l10n.diaryWrongPassphrase;
      } on JournalUnlockThrottled catch (e) {
        _message = l10n.diaryThrottled((e.wait.inMilliseconds / 1000).ceil());
      }
    });
  }

  Future<void> _deleteCloud(AppSession session) async {
    final l10n = AppLocalizations.of(context);
    final ok = await _confirm(l10n.diaryDeleteCloud, l10n.diaryDeleteCloudBody);
    if (ok != true || !mounted) return;
    await _run(() async {
      // Sync stops first, then the cloud copy goes (doc 46).
      await session.consents!.set(
        CloudPurpose.diarySync,
        grant: false,
        policyVersion: session.cloudApi!.config.privacyVersion,
        idempotencyKey: CloudApi.newKey(),
      );
      await session.journalKeys!.deleteCloud();
      _state = null;
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    final l10n = AppLocalizations.of(context);
    final session = SessionScope.maybeOf(context);
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await action();
    } on JournalPassphraseTooShort {
      _message = l10n.diaryPassphraseShort;
    } on CloudError catch (e) {
      _message = e.isNetwork ? l10n.cloudErrorOffline : l10n.cloudErrorGeneric;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    session?.changed();
  }

  Future<bool?> _confirm(String title, String body) => showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        FilledButton(
          key: const Key('diary-confirm'),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(MaterialLocalizations.of(context).okButtonLabel),
        ),
      ],
    ),
  );

  Future<String?> _askNew(String title) => _ask(title, repeat: true);

  /// The passphrase never leaves this dialog except into the keyring.
  Future<String?> _ask(String title, {required bool repeat}) {
    final l10n = AppLocalizations.of(context);
    final first = TextEditingController();
    final second = TextEditingController();
    String? error;
    return showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (repeat) Text(l10n.diaryPassphraseWarning),
              TextField(
                key: const Key('diary-pass'),
                controller: first,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(labelText: l10n.diaryPassphrase),
              ),
              if (repeat)
                TextField(
                  key: const Key('diary-pass-repeat'),
                  controller: second,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: l10n.diaryPassphraseRepeat,
                  ),
                ),
              if (error != null)
                Text(error!, key: const Key('diary-pass-error')),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
            ),
            FilledButton(
              key: const Key('diary-pass-ok'),
              onPressed: () {
                final value = first.text;
                if (repeat &&
                    value.runes.length < JournalKeyring.minPassphrase) {
                  setDialog(() => error = l10n.diaryPassphraseShort);
                  return;
                }
                if (repeat && value != second.text) {
                  setDialog(() => error = l10n.diaryPassphraseMismatch);
                  return;
                }
                Navigator.of(context).pop(value);
              },
              child: Text(MaterialLocalizations.of(context).okButtonLabel),
            ),
          ],
        ),
      ),
    );
  }
}
