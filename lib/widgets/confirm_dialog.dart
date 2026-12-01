import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';

/// Scope preview + explicit confirmation for consequential actions (doc 30).
Future<bool> confirmAction(
  BuildContext context, {
  required String title,
  required String body,
  String? confirmLabel,
}) async {
  final l10n = AppLocalizations.of(context);
  final result = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(confirmLabel ?? l10n.confirm),
        ),
      ],
    ),
  );
  return result ?? false;
}
