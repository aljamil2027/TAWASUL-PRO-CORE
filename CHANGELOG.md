# Changelog

## 0.3.1 — core import, triage, and classification workflows

- Incremented the Android build number to `0.3.1+6` and kept `pubspec.lock` unchanged.
- Added a native Kotlin `com.tawasulpro/device_contacts` MethodChannel for `READ_CONTACTS` runtime permission handling and a single `ContactsContract` phone query, feeding the existing normalized 500-row SQLCipher import pipeline.
- Added explicit `skip`, `merge`, and `overwrite` duplicate strategies with pre/post import breakdowns and rollback-safe snapshots.
- Added the Number Triage Center (مركز فرز الأرقام) for flagged numbers, inline normalization, promotion, and bulk cleanup with FTS5 synchronization.
- Added the Classification Workshop (ورشة التصنيف) for uncategorized, import-batch, operator-prefix, and FTS5 filters with atomic batch category actions.
- Added host unit, repository, and widget tests for the new channels, workflows, and search-index consistency.

## 0.3.0 — clean public baseline

- Published the Flutter application, encrypted local storage, contact features, and import foundations as one clean baseline.
- Kept Android emulator proofs behind an explicit CI gate.
- Excluded private source exports, investigation reports, credentials, contact exports, and generated artifacts.
- Added repository-level ignore rules for environment files, signing material, databases, contact exports, backups, and APK/AAB files.
