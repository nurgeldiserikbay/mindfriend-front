import 'package:material_ui/material_ui.dart';

import '../app/build_config.dart';
import '../app/theme.dart';
import '../l10n/app_localizations.dart';

/// Visible marker that content is draft (doc 19, 22 publication gate).
class DevBuildBanner extends StatelessWidget {
  const DevBuildBanner({super.key});

  @override
  Widget build(BuildContext context) {
    if (BuildConfig.isPublicBuild) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppTheme.spacing * 2,
          vertical: AppTheme.spacing,
        ),
        child: Row(
          children: [
            Icon(
              Icons.science_outlined,
              color: scheme.onTertiaryContainer,
              size: 20,
            ),
            const SizedBox(width: AppTheme.spacing),
            Expanded(
              child: Text(
                AppLocalizations.of(context).devBuildBanner,
                style: TextStyle(color: scheme.onTertiaryContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
