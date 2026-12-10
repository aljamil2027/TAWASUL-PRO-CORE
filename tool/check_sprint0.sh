#!/usr/bin/env bash
set -euo pipefail

if ! command -v flutter >/dev/null 2>&1; then
  echo 'BLOCKED: Flutter SDK is not installed in this environment.' >&2
  exit 2
fi

flutter --version
flutter pub get
flutter analyze
flutter test
./tool/bootstrap_android.sh
flutter build apk --debug --target-platform android-arm64
