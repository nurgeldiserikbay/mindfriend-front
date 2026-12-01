#!/usr/bin/env sh
# Local pre-PR check, mirrors CI.
set -e
flutter gen-l10n
dart fix --apply lib test >/dev/null
dart format lib test
flutter analyze
flutter test "$@"
