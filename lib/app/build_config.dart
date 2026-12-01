/// Build-time flags. Public builds must hide unreviewed (draft/pending) content
/// (docs 19, 55 CR-05). Default is a development build.
abstract final class BuildConfig {
  static const bool isPublicBuild = bool.fromEnvironment('MF_PUBLIC_BUILD');
}
