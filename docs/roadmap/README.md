# Roadmap

## Baseline

The public baseline contains the Flutter shell, Arabic and English presentation, encrypted local storage, contact CRUD, phone normalization, import parsing, duplicate review, migration coverage, and Android proof scripts. Release 0.3.1 adds native device-contacts import, explicit skip/merge/overwrite duplicate strategies, the Number Triage Center, and the Classification Workshop.

## Next work

- Harden backup and recovery without giving a server access to plaintext data.
- Add app-lock and biometric policy after the recovery model is approved.
- Expand relationship history and event evidence with explicit user confirmation.
- Benchmark import and search behavior on representative synthetic datasets.
- Review release signing, privacy documentation, and device compatibility before distribution.

## Scope boundaries

Synchronization, external messaging, AI processing, and automated communication are not implied by this baseline. Each requires a separate threat model, consent model, and device/API feasibility review before implementation.
