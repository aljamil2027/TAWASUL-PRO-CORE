# Import scalability hotfix

Baseline: `main` at `d1ee00a70f343665d5e903b612470b8f2e27a248`.

## Complexity and safety bounds

Let `M` be existing entities, `N` incoming rows, and `P` the total phone values.

| Work | Before | After |
| --- | --- | --- |
| Database duplicate matching | Full existing-entity scan for every incoming row: O(N × M), including repeated phone sets/name similarity | Build canonical-phone and `normalizeForComparison(displayName)` indexes once: O(M + P), followed by O(N + incoming phones) expected hash lookups with constant-bounded fan-out |
| Fuzzy database/intra-file matching | Full DB scans and potentially unbounded same-prefix intra-file scans | At most 150 stored members per fuzzy bucket; skip oversized buckets; at most 20 similarity evaluations per scope, 40 per incoming row |
| Exact match output | Potentially N × M materialized matches for a shared number/name | At most 40 materialized matches per row; truncated fan-out requires review |
| Duplicate snapshot | One entity query plus M serial, awaited phone queries | Two bulk reads (one for an empty entity set), grouping active phones by entity ID in O(M + P) memory work |

With fixed-size names, matching is expected O(M + N + P), not O(N × M).
Fine-grained Levenshtein evaluations additionally cost O(name length squared),
as before, but their **number** is now bounded at `40 × N`. Phone and name
indices use linear memory. Existing entity order and active, nonempty phone
values retain the baseline snapshot contract.

Both bulk reads explicitly retain `is_archived = 0` and
`merged_into_entity_id IS NULL`. Phone activity remains defined by
`entity_phones.is_active = 1`, without redefining baseline archival semantics.
The legacy search-key normalizer is unchanged; comparison indices use the
Sprint 2 comparison normalizer on display names instead of search-index text.
Already-normalized `analyzeRows` callers retain their country and phone flags.

## Review, metrics, and progress

- Oversized fuzzy buckets are counted once per `(scope, bucket)` in
  `skippedBucketCount`; **bucket keys never leave the worker**.
- `comparisons` counts actual fine-grained fuzzy similarity evaluations in
  both scopes, not hash lookups. It is deterministic for the same ordered input.
- Budget exhaustion, oversized buckets, and truncated exact fan-out set
  `matchSearchTruncated`; even a row with no returned match is routed to
  possible-duplicate/manual review, never silently classified as new.
- `parseMs`, `normalizeMs`, and `deduplicateMs` are separate `Stopwatch`
  **delta laps**, not cumulative elapsed readings. `totalMs` includes all
  three worker phases and candidate serialization. Timing does not include
  permission, snapshot I/O, isolate startup, or UI result decoding.
- Metrics contain only integer counts and durations. Progress messages contain
  only `phase`, `processed`, and `total`; no names, phones, notes, IDs, source
  labels, bucket keys, exception text, or stack traces are logged.
- Progress is sent at phase boundaries and every 200 processed records. The
  Arabic card translates phase keys and shows determinate, LTR-grouped counts
  inside the surrounding RTL UI once the total is known.

## Lifecycle and deadlines

1. Explain/request device permission and fetch contacts **before** repository
   initialization or snapshot loading. No DB delay precedes the permission UI.
2. Await bounded repository initialization and a bounded snapshot read.
3. Start a one-shot `Isolate.spawn` worker with structured SendPort messages.
4. Cancellation immediately kills the isolate, including a late-spawn race,
   closes its port/subscription, and resets the page to source selection.
   Operation-generation checks discard late native/SQL/progress completions.
5. Timeouts use the same worker cleanup path and show an Arabic error card
   with Retry, clearing `_busy` without mislabeling a timeout as permission denial.
6. After successful read-only analysis, transition out of the cancellable card
   **before** the existing atomic preview transaction starts. Analysis Cancel
   is not exposed during preview persistence, commit, or rollback. Analysis
   cancellation/timeouts therefore cannot leave partial import DB writes.

Production ceilings are intentionally generous: 3 minutes for native contacts
(and file fetches), 3 minutes each for repository initialization/snapshot read,
and 10 minutes for worker analysis. User deliberation in the explanation dialog
is not timed out. Native/DB read futures themselves cannot be forcibly stopped;
their late results are ignored and they never initiate import writes. The CPU
worker, unlike a detached `Future.timeout` alone, is actually killed.

No schema, migration, dependency, version, append-only rollback switch, or D4
soft-merge rollback guard changes are needed.

## Automated evidence

- `import_scalability_test.dart`: 5,000 existing entities, each with a phone,
  versus 5,000 incoming CSV rows. Twenty common Arabic first names occupy 40%
  of each population; remaining synthetic Arabic names contain no numeric
  suffix shortcut. Repeated analysis verifies deterministic comparison/skip
  counts, indexed exact identity, manual review, and populated delta timings.
  A generous 30-second **host-test** ceiling is secondary to the deterministic
  `comparisons <= 40 * incomingCount` assertion. The test emits one raw
  `IMPORT_SCALE existing=5000 incoming=5000 ...` line, which CI also requires.
- `import_duplicate_snapshot_test.dart`: baseline-reader equivalence, archived
  and non-archived soft-merged exclusion, active/inactive/empty/no-phone cases,
  and exactly two reads at both 1 and 5,000 existing entities.
- `import_worker_test.dart`: real worker progress across all phases, cancellation
  during computation and spawn, pre-start cancellation, timeout, sanitized
  errors, and port cleanup. Cancellation/timeout compare every import table,
  entity/phone/timeline rows, and SQLite `total_changes()` before/after.
- `import_progress_page_test.dart`: Arabic RTL phase/counts, determinate bar,
  Cancel/reset, permission-before-repository ordering, contacts/snapshot/worker
  timeout cards with Retry, ignored late completions, and disposal cleanup.
- Existing Sprint 2 B2/D4/rollback, migration, and full host tests remain enabled.

The existing `TAWASUL PRO CI` workflow remains authoritative for `flutter analyze`,
the full expanded `flutter test` log, and debug/release arm64 APK builds. A
separate evidence step also republishes the exact required host test lines,
benchmark, analyzer result, and complete passed/failed summary in one multiline
check annotation and the job summary, without depending on artifact downloads. Static `IMPORT_TEST_PASS` labels are
emitted only after the relevant assertions succeed, making the requested
per-test proof independent of parallel reporter test-start label suppression. No merge
or auto-merge is part of this hotfix.
