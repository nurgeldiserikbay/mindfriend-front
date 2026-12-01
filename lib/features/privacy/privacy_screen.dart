import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../app/session.dart';
import '../../app/theme.dart';
import '../../data/local_export.dart';
import '../../l10n/app_localizations.dart';
import '../../widgets/confirm_dialog.dart';

/// Writes the export file and opens the system share sheet. Replaceable in
/// tests so no platform channel is touched.
typedef ExportSink = Future<void> Function(String fileName, String json);

Future<void> shareExportFile(String fileName, String json) async {
  final dir = await getTemporaryDirectory();
  final file = File('${dir.path}/$fileName');
  await file.writeAsString(json, flush: true);
  await SharePlus.instance.share(ShareParams(files: [XFile(file.path)]));
}

/// U17 Privacy (local part). Cloud consents, cloud export and account
/// deletion arrive with S4; until then nothing leaves the device.
class PrivacyScreen extends StatelessWidget {
  const PrivacyScreen({super.key, this.sink = shareExportFile});

  final ExportSink sink;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final session = SessionScope.maybeOf(context)!;
    final purposes = [
      l10n.consentSync,
      l10n.consentDiarySync,
      l10n.consentUsage,
      l10n.consentRestrictions,
      l10n.consentAi,
      l10n.consentAnalytics,
    ];
    return Scaffold(
      appBar: AppBar(title: Text(l10n.privacyTitle)),
      body: ListView(
        padding: const EdgeInsets.all(AppTheme.spacing * 2),
        children: [
          Text(l10n.privacyLocalOnly, style: theme.textTheme.bodyLarge),
          const SizedBox(height: AppTheme.spacing * 2),
          Semantics(
            header: true,
            child: Text(
              l10n.privacyConsentsTitle,
              style: theme.textTheme.titleMedium,
            ),
          ),
          for (final p in purposes)
            ListTile(
              title: Text(p),
              trailing: Text(
                p == l10n.consentSync &&
                        (session.consents?.granted('sync') ?? false)
                    ? l10n.consentOn
                    : l10n.consentOff,
              ),
              dense: true,
            ),
          Text(l10n.privacyConsentsNote, style: theme.textTheme.bodySmall),
          const Divider(height: AppTheme.spacing * 4),
          Semantics(
            header: true,
            child: Text(
              l10n.privacyExportTitle,
              style: theme.textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: AppTheme.spacing),
          Text(l10n.privacyExportBody),
          const SizedBox(height: AppTheme.spacing),
          OutlinedButton(
            key: const Key('privacy-export'),
            onPressed: () => _export(context, session),
            child: Text(l10n.privacyExport),
          ),
          const Divider(height: AppTheme.spacing * 4),
          Semantics(
            header: true,
            child: Text(
              l10n.privacyDeleteTitle,
              style: theme.textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: AppTheme.spacing),
          Text(l10n.privacyDeleteBody),
          const SizedBox(height: AppTheme.spacing),
          OutlinedButton(
            key: const Key('privacy-delete'),
            style: OutlinedButton.styleFrom(
              foregroundColor: theme.colorScheme.error,
            ),
            onPressed: () => _delete(context, session),
            child: Text(l10n.privacyDelete),
          ),
        ],
      ),
    );
  }

  Future<void> _export(BuildContext context, AppSession session) async {
    final l10n = AppLocalizations.of(context);
    final ok = await confirmAction(
      context,
      title: l10n.privacyExportTitle,
      body: l10n.privacyExportWarning,
      confirmLabel: l10n.privacyExport,
    );
    if (!ok) return;
    final data = buildLocalExport(
      session.database!.db,
      journal: session.journal!,
      exportedAt: session.now(),
    );
    final date = session.today.toString();
    try {
      await sink(
        'mindfriend-export-$date.json',
        const JsonEncoder.withIndent(' ').convert(data),
      );
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(SnackBar(content: Text(l10n.privacyExportFailed)));
      }
    }
  }

  Future<void> _delete(BuildContext context, AppSession session) async {
    final l10n = AppLocalizations.of(context);
    final ok = await confirmAction(
      context,
      title: l10n.privacyDeleteConfirmTitle,
      body: l10n.privacyDeleteConfirmBody,
      confirmLabel: l10n.privacyDelete,
    );
    if (!ok || !context.mounted) return;
    Navigator.of(context).popUntil((r) => r.isFirst);
    await session.deleteLocalData();
  }
}
