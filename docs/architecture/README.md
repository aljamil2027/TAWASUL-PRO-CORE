# Architecture

TAWASUL PRO is a local-first Flutter application with an Android-first delivery path.

## Boundaries

- `lib/core/` contains storage, identity, phone normalization, text normalization, settings, and security primitives.
- `lib/features/contacts/` owns contact domain models, repository operations, and contact screens.
- `lib/features/import/` owns parsers, review models, device-contact access, import transactions, and the import UI.
- `lib/app/` owns the application shell, navigation destinations, and settings surfaces.
- `test/` exercises pure and host-compatible logic without requiring a device.
- `integration_test/` exercises encrypted storage and Android behavior that cannot be proven by host tests alone.

## Data flow

The UI calls feature repositories. Repositories use the encrypted database and typed domain models. External applications are opened only through explicit user actions; the app does not silently send contact data.

## Localization

Arabic RTL is the default interface direction and English LTR is available in settings. The current source uses the small `lib/core/ui/app_copy.dart` translation helper; no generated localization bundle is required by this baseline.
