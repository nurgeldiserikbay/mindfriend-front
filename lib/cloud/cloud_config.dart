/// Where the optional cloud lives. Cloud is off unless a build passes
/// `--dart-define=MF_CLOUD_BASE_URL=...`; local use never depends on it
/// (FR-01). Hosting is an owner decision, so no URL is built in.
class CloudConfig {
  const CloudConfig._(this.baseUri, this.termsVersion, this.privacyVersion);

  /// Null when cloud features are off.
  final Uri? baseUri;

  /// Cloud terms version the user accepts on sign-in (doc 27 AUTH-26).
  final String termsVersion;

  /// Privacy policy version recorded with each cloud consent.
  final String privacyVersion;

  bool get enabled => baseUri != null;

  static const disabled = CloudConfig._(null, '', '');

  /// https only; plain http is accepted for a local development server in
  /// non-public builds. Anything else disables cloud rather than guessing.
  factory CloudConfig.parse(
    String raw, {
    required bool publicBuild,
    String termsVersion = 'dev',
    String privacyVersion = 'dev',
  }) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || !uri.hasAuthority || uri.hasQuery || uri.hasFragment) {
      return disabled;
    }
    final local = const {
      'localhost',
      '127.0.0.1',
      '10.0.2.2',
    }.contains(uri.host);
    final ok =
        uri.scheme == 'https' ||
        (uri.scheme == 'http' && local && !publicBuild);
    if (!ok || termsVersion.isEmpty || privacyVersion.isEmpty) return disabled;
    final path = uri.path.endsWith('/')
        ? uri.path.substring(0, uri.path.length - 1)
        : uri.path;
    return CloudConfig._(uri.replace(path: path), termsVersion, privacyVersion);
  }

  factory CloudConfig.fromEnvironment({required bool publicBuild}) =>
      CloudConfig.parse(
        const String.fromEnvironment('MF_CLOUD_BASE_URL'),
        publicBuild: publicBuild,
        termsVersion: const String.fromEnvironment(
          'MF_CLOUD_TERMS_VERSION',
          defaultValue: 'dev',
        ),
        privacyVersion: const String.fromEnvironment(
          'MF_PRIVACY_VERSION',
          defaultValue: 'dev',
        ),
      );

  Uri resolve(String path) => baseUri!.replace(path: '${baseUri!.path}$path');
}
