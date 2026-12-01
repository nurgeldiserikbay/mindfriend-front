import 'package:material_ui/material_ui.dart';

import '../app/build_config.dart';
import '../l10n/app_localizations.dart';

/// Marks unreviewed content in development builds (doc 22, 24).
class DraftBadge extends StatelessWidget {
  const DraftBadge({super.key});

  @override
  Widget build(BuildContext context) {
    if (BuildConfig.isPublicBuild) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: scheme.tertiaryContainer,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          AppLocalizations.of(context).draftBadge,
          style: TextStyle(color: scheme.onTertiaryContainer),
        ),
      ),
    );
  }
}
