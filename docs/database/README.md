# Database

The application uses SQLCipher through `sqflite_sqlcipher` for its local database.

## Rules

- Schema changes are versioned and tested through migration paths.
- Contact phone numbers are stored as child records so multiple numbers and normalized search values remain explicit.
- Import jobs, review items, duplicate candidates, and rollback state are persisted transactionally.
- The database key is generated from secure random material and stored through the Android Keystore-backed secure-storage plugin.
- If a database file exists but its key is unavailable, the key store fails closed and never generates a replacement key.
- Test databases use per-run ephemeral keys and are removed during test cleanup.

## Proofs

Host tests cover model and schema behavior. Android integration tests cover real SQLCipher open, migration, close/reopen persistence, encrypted-file smoke checks, and bounded import rollback behavior.
