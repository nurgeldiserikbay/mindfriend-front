import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../app/session.dart';
import '../../app/theme.dart';
import '../../cloud/account_client.dart';
import '../../cloud/cloud_api.dart';
import '../../cloud/cloud_auth.dart';
import '../../l10n/app_localizations.dart';

typedef ArchiveSink = Future<void> Function(String fileName, Uint8List bytes);

Future<void> shareArchiveFile(String fileName, Uint8List bytes) async {
  final dir = await getTemporaryDirectory();
  final file = File('${dir.path}/$fileName');
  await file.writeAsBytes(bytes, flush: true);
  await SharePlus.instance.share(ShareParams(files: [XFile(file.path)]));
}

/// U17 cloud part: export of the account's cloud data and account
/// deletion (doc 27, 50, 51). Both ask for a fresh code when the server
/// wants a recent sign-in.
class CloudDataSection extends StatefulWidget {
  const CloudDataSection({super.key});

  /// Replaces the share sheet in tests (no platform channel).
  @visibleForTesting
  static ArchiveSink? sinkOverride;

  @override
  State<CloudDataSection> createState() => _CloudDataSectionState();
}

class _CloudDataSectionState extends State<CloudDataSection> {
  ExportJob? _job;
  bool _busy = false;
  String? _message;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final session = SessionScope.maybeOf(context)!;
    if (session.accountClient == null) return const SizedBox.shrink();
    final job = _job;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.cloudDataTitle,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        Text(l10n.cloudExportBody),
        if (job == null || !(job.pending || job.ready))
          OutlinedButton(
            key: const Key('cloud-export'),
            onPressed: _busy ? null : () => _run(session, _request),
            child: Text(l10n.cloudExport),
          ),
        if (job != null && job.pending)
          OutlinedButton(
            key: const Key('cloud-export-check'),
            onPressed: _busy ? null : () => _run(session, _check),
            child: Text(l10n.cloudExportCheck),
          ),
        if (job != null && job.ready)
          FilledButton(
            key: const Key('cloud-export-download'),
            onPressed: _busy ? null : () => _run(session, _download),
            child: Text(l10n.cloudExportDownload),
          ),
        if (_message != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_message!, key: const Key('cloud-data-status')),
          ),
        const SizedBox(height: AppTheme.spacing),
        TextButton(
          key: const Key('account-delete'),
          style: TextButton.styleFrom(
            foregroundColor: Theme.of(context).colorScheme.error,
          ),
          onPressed: _busy ? null : () => _delete(session),
          child: Text(l10n.accountDelete),
        ),
      ],
    );
  }

  String _jobMessage(AppLocalizations l10n, ExportJob job) =>
      switch (job.status) {
        'pending' || 'running' => l10n.cloudExportPending,
        'completed' => l10n.cloudExportReady,
        'expired' => l10n.cloudExportExpired,
        _ => l10n.cloudExportFailed,
      };

  Future<void> _request(AppSession s, AppLocalizations l10n) async {
    final job = await s.accountClient!.requestExport();
    _job = job;
    _message = _jobMessage(l10n, job);
  }

  Future<void> _check(AppSession s, AppLocalizations l10n) async {
    final job = await s.accountClient!.exportStatus(_job!.id);
    _job = job;
    _message = _jobMessage(l10n, job);
  }

  Future<void> _download(AppSession s, AppLocalizations l10n) async {
    final bytes = await s.accountClient!.download(_job!.id);
    final date = DateTime.now().toIso8601String().substring(0, 10);
    await (CloudDataSection.sinkOverride ?? shareArchiveFile)(
      'mindfriend-cloud-export-$date.zip',
      bytes,
    );
    _job = null;
    _message = l10n.cloudExportSaved;
  }

  /// Runs [action]; on `recent_auth_required` asks for a code once and
  /// repeats it.
  Future<bool> _run(
    AppSession session,
    Future<void> Function(AppSession, AppLocalizations) action,
  ) async {
    final l10n = AppLocalizations.of(context);
    setState(() => _busy = true);
    var ok = false;
    try {
      try {
        await action(session, l10n);
      } on CloudError catch (e) {
        if (!AccountClient.needsRecentAuth(e) || !mounted) rethrow;
        final again = await showDialog<bool>(
          context: context,
          builder: (_) => ReauthDialog(session: session),
        );
        if (again != true) {
          _message = l10n.reauthNeeded;
          return false;
        }
        await action(session, l10n);
      }
      ok = true;
    } on CloudError catch (e) {
      _message = e.isNetwork ? l10n.cloudErrorOffline : l10n.cloudErrorGeneric;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    return ok;
  }

  Future<void> _delete(AppSession session) async {
    final l10n = AppLocalizations.of(context);
    var deleteLocal = false;
    var typed = '';
    final word = l10n.accountDeleteWord;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          title: Text(l10n.accountDeleteTitle),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(l10n.accountDeleteBody),
                CheckboxListTile(
                  key: const Key('account-delete-local'),
                  value: deleteLocal,
                  onChanged: (v) => setDialog(() => deleteLocal = v ?? false),
                  title: Text(l10n.accountDeleteLocal),
                ),
                TextField(
                  key: const Key('account-delete-word'),
                  decoration: InputDecoration(
                    labelText: l10n.accountDeleteType(word),
                  ),
                  onChanged: (v) => setDialog(() => typed = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
            ),
            FilledButton(
              key: const Key('account-delete-confirm'),
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
              ),
              onPressed: typed.trim().toLowerCase() == word.toLowerCase()
                  ? () => Navigator.of(context).pop(true)
                  : null,
              child: Text(l10n.accountDelete),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    final ok = await _run(session, (s, _) async {
      await s.accountClient!.deleteAccount();
    });
    if (ok) await session.accountDeleted(deleteLocalCopy: deleteLocal);
  }
}

/// Fresh sign-in by code for the same account (recent authentication).
class ReauthDialog extends StatefulWidget {
  const ReauthDialog({super.key, required this.session});

  final AppSession session;

  @override
  State<ReauthDialog> createState() => _ReauthDialogState();
}

class _ReauthDialogState extends State<ReauthDialog> {
  final _email = TextEditingController();
  final _code = TextEditingController();
  String? _challenge;
  String? _error;
  bool _busy = false;
  String? _sendKey;
  String? _verifyKey;

  @override
  void dispose() {
    _email.dispose();
    _code.dispose();
    super.dispose();
  }

  CloudAuth get _auth => CloudAuth(widget.session.cloudApi!);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.reauthTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.reauthBody),
          TextField(
            key: const Key('reauth-email'),
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            enabled: _challenge == null,
            decoration: InputDecoration(labelText: l10n.accountEmail),
            onChanged: (_) => _sendKey = null,
          ),
          if (_challenge != null)
            TextField(
              key: const Key('reauth-code'),
              controller: _code,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: l10n.accountCode),
              onChanged: (_) => _verifyKey = null,
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _error!,
                key: const Key('reauth-error'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        FilledButton(
          key: Key(_challenge == null ? 'reauth-send' : 'reauth-verify'),
          onPressed: _busy ? null : (_challenge == null ? _send : _verify),
          child: Text(
            _challenge == null ? l10n.accountSendCode : l10n.accountVerify,
          ),
        ),
      ],
    );
  }

  Future<void> _send() async {
    final l10n = AppLocalizations.of(context);
    setState(() => _busy = true);
    try {
      final id = await _auth.requestCode(
        email: _email.text,
        deviceId: widget.session.cloud!.deviceId,
        idempotencyKey: _sendKey ??= CloudApi.newKey(),
      );
      setState(() {
        _challenge = id;
        _error = null;
      });
    } on CloudError catch (e) {
      setState(
        () => _error = e.isNetwork
            ? l10n.cloudErrorOffline
            : l10n.cloudErrorGeneric,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verify() async {
    final l10n = AppLocalizations.of(context);
    setState(() => _busy = true);
    try {
      final outcome = await _auth.verify(
        challengeId: _challenge!,
        code: _code.text,
        deviceId: widget.session.cloud!.deviceId,
        idempotencyKey: _verifyKey ??= CloudApi.newKey(),
      );
      if (outcome is! SignedIn) {
        // A code for an address without an account: not this account.
        setState(() => _error = l10n.reauthOtherAccount);
        return;
      }
      await widget.session.cloud!.reauthenticated(outcome.grant);
      if (mounted) Navigator.of(context).pop(true);
    } on CloudError catch (e) {
      setState(
        () => _error = switch (e.code) {
          'different_account' => l10n.reauthOtherAccount,
          _ when e.isNetwork => l10n.cloudErrorOffline,
          _ => l10n.cloudErrorCode,
        },
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}
