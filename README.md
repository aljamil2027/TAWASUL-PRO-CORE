# TAWASUL PRO — التواصل الذكي

TAWASUL PRO is an Android-first, offline-first Flutter workspace for private relationship and contact records. The application keeps its data in an encrypted local SQLCipher database and does not seed personal data.

This repository is the clean public baseline. Private source exports, investigation reports, credentials, contact exports, and build artifacts are intentionally excluded.

## Repository layout

- `lib/` — Flutter application code, domain models, encrypted storage, and feature modules (contacts, import, triage, classification).
- `test/` — host unit, parser, schema, security, and widget tests.
- `integration_test/` — Android SQLCipher, migration, contact, and import proofs.
- `assets/` — launcher and branding assets used by the Android bootstrap.
- `tool/` — reproducible Android host setup and bounded proof scripts.
- `docs/architecture/` — application boundaries and module responsibilities.
- `docs/database/` — schema, migration, and key-storage notes.
- `docs/security/` — security boundary and release checklist.
- `docs/roadmap/` — public roadmap and scope boundaries.
- `.github/workflows/ci.yml` — automatic quick validation and the opt-in Android proof gate.

## Local build and checks

Use Flutter 3.50 or a compatible stable SDK:

```bash
flutter pub get
flutter analyze
flutter test
./tool/check_sprint0.sh
```

To prepare an Android host and build the release APK:

```bash
./tool/bootstrap_android.sh
flutter build apk --release --target-platform android-arm64
```

The bootstrap script supplies the Android launcher identity and the project-specific build settings. It is safe to run again on a clean checkout.

## CI policy

Every push runs the quick job: dependency resolution, Dart analysis, host tests, release arm64 APK build, and AAPT2 launcher verification. The Android emulator proof is intentionally opt-in through the `run_android_proof` workflow input, a `v*` tag, or `[android-proof]` in a commit message.

## Security boundary

The database key is generated at runtime and stored through the Android Keystore-backed secure-storage implementation. If an existing database cannot retrieve its key, the application fails closed instead of creating an empty replacement. The on-disk header assertion is a smoke test, not an independent cryptographic audit. Do not store irreplaceable personal data in an unreviewed development build.
