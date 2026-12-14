import 'dart:convert';

import 'package:sqflite_sqlcipher/sqflite.dart';

import '../../../core/identity/identity_models.dart';
import '../../../core/identity/tag_slugger.dart';
import '../../../core/identity/uuid_value.dart';
import '../../../core/phone/phone_intelligence_engine.dart';
import '../../../core/text/arabic_text_normalizer.dart';
import '../../triage/domain/triage_models.dart';
import '../domain/import_models.dart';
import 'import_recovery.dart';

/// Callback used by the UI and the 5,000-row proof. It is called after each
/// bounded commit/rollback chunk so progress never waits for the full import.
typedef ImportProgressCallback = void Function(ImportProgress progress);

/// Conservative bind-variable limits shared by import SQL builders and tests.
///
/// The transaction still contains at most 500 source records. These smaller
/// statement limits are independent: a single INSERT or IN clause must never
/// depend on the host SQLite/SQLCipher build accepting more than the selected
/// number of bound values.
class ImportSqlLimits {
  static const int maxBindVariablesPerStatement = 800;
  static const int maxInClauseValues = 500;

  const ImportSqlLimits._();

  static int rowsPerInsertStatement(int columnCount, int rowCount) {
    if (columnCount < 1 || rowCount < 1) {
      throw ArgumentError('columnCount and rowCount must be positive.');
    }
    final limit = maxBindVariablesPerStatement ~/ columnCount;
    if (limit < 1) {
      throw ArgumentError.value(columnCount, 'columnCount', 'Too many columns for the bind-variable limit.');
    }
    return limit < rowCount ? limit : rowCount;
  }

  static Iterable<List<T>> chunkValues<T>(List<T> values, {int maxItems = maxInClauseValues}) sync* {
    if (maxItems < 1) {
      throw ArgumentError.value(maxItems, 'maxItems', 'Must be positive.');
    }
    for (var start = 0; start < values.length; start += maxItems) {
      final end = (start + maxItems) > values.length ? values.length : start + maxItems;
      yield values.sublist(start, end);
    }
  }
}

/// SQLCipher persistence for import previews, decisions, journal entries, and
/// full rollback. All high-volume write batches are bounded at 500 rows to
/// keep the UI responsive and to make a power loss leave a recoverable journal.
class ImportRepository {
  final Database database;
  final String defaultCountryCode;

  const ImportRepository(
    this.database, {
    this.defaultCountryCode = '+967',
  });

  Future<List<ExistingEntityForDuplicate>> duplicateSnapshot() async {
    final entities = await database.query(
      'entities',
      columns: <String>['id', 'display_name', 'search_normalized'],
      where: 'is_archived = 0 AND merged_into_entity_id IS NULL',
      orderBy: 'updated_at_utc DESC',
    );
    if (entities.isEmpty) {
      return const <ExistingEntityForDuplicate>[];
    }
    // Exactly two bulk reads, independent of entity count. Keep B2's filter
    // on BOTH reads: phones belonging to archived/absorbed entities must not
    // leak back into the detector through a broader phone snapshot.
    final phoneRows = await database.rawQuery(
      'SELECT p.entity_id, p.raw_number, p.normalized_e164 '
      'FROM entity_phones p INNER JOIN entities e ON e.id = p.entity_id '
      'WHERE p.is_active = 1 AND e.is_archived = 0 '
      'AND e.merged_into_entity_id IS NULL '
      'ORDER BY p.entity_id, p.position, p.rowid',
    );
    final phonesByEntity = <String, List<String>>{};
    for (final phoneRow in phoneRows) {
      final phone = phoneRow['normalized_e164'] as String? ?? '';
      if (phone.isNotEmpty && PhoneIntelligenceEngine(defaultCountryCode: defaultCountryCode)
          .classify(phoneRow['raw_number'] as String).plausible) {
        phonesByEntity.putIfAbsent(phoneRow['entity_id'] as String, () => <String>[]).add(phone);
      }
    }
    return entities
        .map((entity) {
          final id = entity['id'] as String;
          return ExistingEntityForDuplicate(
            id: id,
            displayName: entity['display_name'] as String? ?? '',
            normalizedName: ArabicTextNormalizer.normalize(
              entity['search_normalized'] as String? ?? entity['display_name'] as String? ?? '',
            ),
            normalizedPhones: phonesByEntity[id] ?? const <String>[],
          );
        })
        .toList(growable: false);
  }

  Future<ImportAnalysis> prepare(ImportAnalysis analysis, List<ExistingEntityForDuplicate> existing) async {
    return planRecovery(analysis, existing, await _representedSources());
  }

  Future<Map<String, String>> _representedSources() async {
    final rows = await database.rawQuery('''
SELECT i.source_row_hash, i.entity_id FROM import_job_items i
JOIN import_jobs j ON j.id = i.job_id JOIN entities e ON e.id = i.entity_id
WHERE i.source_row_hash IS NOT NULL AND i.action IN ('inserted','merged')
AND j.status = 'committed' AND j.rollback_state = 'idle' AND e.merged_into_entity_id IS NULL
''');
    return {for (final row in rows) row['source_row_hash'] as String: row['entity_id'] as String};
  }

  Future<Map<PhoneSyntaxClass, int>> suspectKeyCounts() async {
    final rows = await database.rawQuery('''
SELECT p.raw_number FROM entity_phones p JOIN entities e ON e.id = p.entity_id
WHERE p.normalized_e164 <> '' AND e.merged_into_entity_id IS NULL
''');
    final engine = PhoneIntelligenceEngine(defaultCountryCode: defaultCountryCode);
    final counts = <PhoneSyntaxClass, int>{};
    for (final row in rows) {
      final result = engine.classify(row['raw_number'] as String);
      if (!result.plausible) counts.update(result.syntaxClass, (n) => n + 1, ifAbsent: () => 1);
    }
    return counts;
  }

  // Give each occurrence a separate key per historical job, even when a
  // multi-phone candidate generated multiple queue entries.
  Future<Map<String, List<String>>> _pendingSources(DatabaseExecutor db) async {
    final rows = await db.rawQuery('''
SELECT id, job_id, source_candidate_id, source_row_json FROM number_triage_items
WHERE status = 'pending' AND entity_id IS NULL AND source_row_json IS NOT NULL
ORDER BY job_id, rowid
''');
    final result = <String, List<String>>{};
    final jobs = <String?, SourceOccurrences>{};
    final keys = <(String?, String), String>{};
    for (final row in rows) {
      final job = row['job_id'] as String?;
      final candidate = row['source_candidate_id'] as String;
      final key = keys.putIfAbsent((job, candidate), () {
        final json = jsonDecode(row['source_row_json'] as String) as Map<String, Object?>;
        return jobs.putIfAbsent(job, SourceOccurrences.new).next(ImportContactRow.fromJson(json));
      });
      result.putIfAbsent(key, () => <String>[]).add(row['id'] as String);
    }
    return result;
  }

  Future<String> createPreviewJob(ImportAnalysis analysis) async {
    final jobId = UuidValue.v4();
    final now = _nowUtc();
    await database.transaction<void>((transaction) async {
      final batch = transaction.batch();
      batch.insert('import_jobs', <String, Object?>{
        'id': jobId,
        'source_type': analysis.sourceType.wireValue,
        'source_label': analysis.sourceLabel,
        'status': ImportJobStatus.preview.wireValue,
        'rollback_state': 'idle',
        'total_rows': analysis.totalRows,
        'inserted_count': 0,
        'merged_count': 0,
        'skipped_count': 0,
        'overwritten_count': 0,
        'duplicate_skipped_count': 0,
        'flagged_count': 0,
        'created_at_utc': now,
      });
      for (final candidate in analysis.candidates) {
        if (candidate.representedBy != null) continue;
        for (final match in candidate.matches) {
          batch.insert(
            'duplicate_candidates',
            <String, Object?>{
              'id': UuidValue.stable(
                'duplicate-$jobId-${candidate.candidateId}-${match.existingEntityId ?? match.matchedCandidateId}',
              ),
              'job_id': jobId,
              // The source row is not an entity until the user explicitly
              // commits it. Keeping entity_a_id nullable prevents a fake
              // staging entity from polluting the user's contact list.
              'entity_a_id': null,
              'entity_b_id': match.existingEntityId,
              'matched_candidate_id': match.matchedCandidateId,
              'match_scope': match.isIntraFile ? 'intra_file' : 'database',
              'source_candidate_id': candidate.candidateId,
              'source_row_json': jsonEncode(candidate.row.toJson()),
              'match_reason': match.reason.wireValue,
              'confidence_score': match.confidenceScore,
              'status': DuplicateCandidateStatus.pending.wireValue,
              'created_at_utc': now,
            },
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
        }
      }
      await batch.commit(noResult: true);

      final triageRows = _triageRowsFor(analysis, jobId, now, await _pendingSources(transaction));
      for (final chunk in ImportSqlLimits.chunkValues(triageRows)) {
        final triageBatch = transaction.batch();
        for (final row in chunk) {
          triageBatch.insert(
            'number_triage_items',
            row,
            conflictAlgorithm: ConflictAlgorithm.abort,
          );
        }
        await triageBatch.commit(noResult: true);
      }
    });
    return jobId;
  }

  List<Map<String, Object?>> _triageRowsFor(
    ImportAnalysis analysis,
    String jobId,
    String now,
    Map<String, List<String>> pending,
  ) {
    final occurrences = SourceOccurrences();
    final rows = <Map<String, Object?>>[];
    for (final candidate in analysis.candidates) {
      final key = occurrences.next(candidate.row);
      if (candidate.representedBy != null || pending.containsKey(key)) continue;
      final sourceRowJson = jsonEncode(candidate.row.toJson());
      void addRow(
        TriageIssueType issueType,
        String rawNumber,
        String normalizedE164,
      ) {
        rows.add(<String, Object?>{
          'id': UuidValue.v4(),
          'job_id': jobId,
          'source_type': analysis.sourceType.wireValue,
          'source_label': analysis.sourceLabel,
          'source_candidate_id': candidate.candidateId,
          'display_name': candidate.row.displayName,
          'raw_number': rawNumber,
          'normalized_e164': normalizedE164,
          'issue_type': issueType.wireValue,
          'status': TriageItemStatus.pending.wireValue,
          'source_row_json': sourceRowJson,
          'created_at_utc': now,
        });
      }

      switch (candidate.classification) {
        case ImportClassification.incompletePhone:
          for (var index = 0; index < candidate.row.phones.length; index++) {
            final phone = candidate.row.phones[index];
            if (phone.isIncomplete ||
                (!phone.isServiceCode && phone.normalizedE164.isEmpty)) {
              addRow(
                TriageIssueType.incompletePhone,
                phone.rawNumber,
                phone.normalizedE164,
              );
            }
          }
        case ImportClassification.noPhone:
          addRow(TriageIssueType.noPhone, '', '');
        case ImportClassification.serviceCode:
          for (var index = 0; index < candidate.row.phones.length; index++) {
            final phone = candidate.row.phones[index];
            if (phone.isServiceCode) {
              addRow(
                TriageIssueType.serviceCode,
                phone.rawNumber,
                phone.normalizedE164,
              );
            }
          }
        case ImportClassification.possibleDuplicate:
          final phone = candidate.row.phones.firstOrNull;
          addRow(
            TriageIssueType.ambiguousDuplicate,
            phone?.rawNumber ?? '',
            phone?.normalizedE164 ?? '',
          );
        case ImportClassification.newRecord:
        case ImportClassification.exactPhone:
          break;
      }
    }
    return rows;
  }

  Future<ImportJobRecord?> findJob(String id) async {
    final rows = await database.query('import_jobs', where: 'id = ?', whereArgs: <Object?>[id], limit: 1);
    return rows.isEmpty ? null : ImportJobRecord.fromRow(rows.single);
  }

  Future<List<ImportJobRecord>> listJobs() async {
    final rows = await database.query('import_jobs', orderBy: 'created_at_utc DESC');
    return rows.map(ImportJobRecord.fromRow).toList(growable: false);
  }

  /// Persisted service-code source rows still awaiting a sorting decision.
  Future<Set<String>> pendingServiceCandidateIds(String jobId) async {
    final rows = await database.rawQuery(
      "SELECT DISTINCT source_candidate_id FROM number_triage_items "
      "WHERE job_id = ? AND issue_type = 'service_code' AND status = 'pending' AND service_choice = '' "
      "AND (entity_id IS NULL OR entity_id IN (SELECT id FROM entities WHERE merged_into_entity_id IS NULL))",
      <Object?>[jobId],
    );
    return rows.map((row) => row['source_candidate_id'] as String).toSet();
  }

  Future<int> pendingDuplicateCount() async {
    final rows = await database.rawQuery(
      "SELECT COUNT(*) AS count FROM duplicate_candidates WHERE status = 'pending'",
    );
    return (rows.single['count'] as int?) ?? 0;
  }

  Future<void> commit(
    String jobId,
    ImportAnalysis preview, {
    ImportProgressCallback? onProgress,
    int chunkSize = 500,
  }) async {
    if (chunkSize < 1 || chunkSize > 500) {
      throw ArgumentError.value(chunkSize, 'chunkSize', 'Use a chunk between 1 and 500 rows.');
    }
    final job = await findJob(jobId);
    if (job == null) {
      throw StateError('Import job $jobId was not found.');
    }
    if (job.status != ImportJobStatus.preview) {
      throw StateError('Import job $jobId is no longer a preview.');
    }
    // A caller may have passed raw parser skips instead of the prepared
    // preview. Reconcile the journal before restoring missing contacts so a
    // replay of a previously represented source does not create duplicates.
    final analysis = preview.candidates.any((c) => c.requiredContact && c.decision != ImportDecision.createNew)
        ? planRecovery(preview, const [], await _representedSources(), contactsOnly: true)
        : preview;
    if (analysis.totalRows != job.totalRows || analysis.candidates.any((c) =>
        (c.representedBy != null || c.classification == ImportClassification.serviceCode) &&
        c.decision != ImportDecision.skip)) {
      throw StateError('تغيّرت خطة الاستيراد؛ أعد المعاينة.');
    }
    if (analysis.hasUnresolvedReview) {
      throw StateError('كل حالات التكرار تحتاج قراراً صريحاً قبل اعتماد الاستيراد.');
    }

    final pending = await _pendingSources(database);
    final occurrences = SourceOccurrences();
    final targets = <String, String>{};
    var inserted = 0;
    var merged = 0;
    var skipped = 0;
    var overwritten = 0;
    final candidates = analysis.candidates;
    for (var start = 0; start < candidates.length; start += chunkSize) {
      final end = (start + chunkSize) > candidates.length ? candidates.length : start + chunkSize;
      final chunk = candidates.sublist(start, end);
      var chunkInserted = 0;
      var chunkMerged = 0;
      var chunkSkipped = 0;
      var chunkOverwritten = 0;

      await database.transaction<void>((transaction) async {
        // Queue every write for this chunk before crossing the database
        // boundary. Reads needed for merge decisions and snapshots stay inside
        // the transaction, but entities, profiles, phones, history, journal,
        // and duplicate-resolution writes all travel in this one Batch.
        final batch = transaction.batch();
        final tagRows = (await transaction.query('tags') as List).cast<Map<String, Object?>>();
        final tagCache = <String, Map<String, Object?>>{};
        for (final tag in tagRows) {
          final key = ArabicTextNormalizer.normalizeForComparison(tag['name'] as String? ?? '');
          if (key.isNotEmpty) tagCache.putIfAbsent(key, () => tag);
        }
        final occupiedTagSlugs = tagRows.map((tag) => tag['slug'] as String? ?? '').toSet();
        final newEntities = <_QueuedImportEntity>[];
        final journals = <_QueuedImportJournal>[];
        final mergeEntityIds = chunk
            .where(
              (candidate) =>
                  candidate.decision == ImportDecision.merge ||
                  candidate.decision == ImportDecision.overwrite,
            )
            .map((candidate) => candidate.primaryMatch?.existingEntityId)
            .whereType<String>()
            .toSet();
        final mergeSnapshots = await _loadEntitySnapshots(transaction, mergeEntityIds);
        for (final candidate in chunk) {
          switch (candidate.decision) {
            case ImportDecision.createNew:
              final queued = _buildNewEntity(candidate.row);
              targets[candidate.candidateId] = queued.id;
              newEntities.add(queued);
              journals.add(
                _QueuedImportJournal(
                  candidate: candidate,
                  action: ImportAction.inserted,
                  entityId: queued.id,
                  snapshot: null,
                  resolveDuplicate: candidate.matches.isNotEmpty,
                  entityAId: queued.id,
                  duplicateStatus: DuplicateCandidateStatus.dismissed,
                ),
              );
              chunkInserted++;
            case ImportDecision.merge:
              final match = candidate.primaryMatch;
              final existingEntityId = match?.existingEntityId;
              if (match == null || existingEntityId == null) {
                throw StateError('لا يمكن دمج صف بلا سجل موجود محدد.');
              }
              final projectedSnapshot = mergeSnapshots[existingEntityId];
              if (projectedSnapshot == null) {
                throw StateError('لا يمكن دمج سجل غير موجود: $existingEntityId');
              }
              final snapshotBefore = _cloneImportSnapshot(projectedSnapshot);
              _queueMergeIntoExisting(
                batch,
                existingEntityId,
                candidate.row,
                projectedSnapshot,
                tagCache,
                occupiedTagSlugs,
              );
              journals.add(
                _QueuedImportJournal(
                  candidate: candidate,
                  action: ImportAction.merged,
                  entityId: existingEntityId,
                  snapshot: snapshotBefore,
                  resolveDuplicate: true,
                  entityAId: existingEntityId,
                  duplicateStatus: DuplicateCandidateStatus.merged,
                ),
              );
              chunkMerged++;
            case ImportDecision.overwrite:
              final match = candidate.primaryMatch;
              final existingEntityId = match?.existingEntityId;
              if (match == null || existingEntityId == null) {
                throw StateError('لا يمكن استبدال صف بلا سجل موجود محدد.');
              }
              final projectedSnapshot = mergeSnapshots[existingEntityId];
              if (projectedSnapshot == null) {
                throw StateError('لا يمكن استبدال سجل غير موجود: $existingEntityId');
              }
              final snapshotBefore = _cloneImportSnapshot(projectedSnapshot);
              _queueOverwriteIntoExisting(
                batch,
                existingEntityId,
                candidate.row,
                projectedSnapshot,
                tagCache,
                occupiedTagSlugs,
              );
              journals.add(
                _QueuedImportJournal(
                  candidate: candidate,
                  action: ImportAction.merged,
                  entityId: existingEntityId,
                  snapshot: snapshotBefore,
                  resolveDuplicate: true,
                  entityAId: existingEntityId,
                  duplicateStatus: DuplicateCandidateStatus.merged,
                ),
              );
              chunkOverwritten++;
            case ImportDecision.skip:
              final match = candidate.primaryMatch;
              final kept = candidate.representedBy ?? match?.existingEntityId ?? targets[match?.matchedCandidateId];
              if (kept != null) targets[candidate.candidateId] = kept;
              journals.add(
                _QueuedImportJournal(
                  candidate: candidate,
                  action: ImportAction.skipped,
                  entityId: kept,
                  snapshot: null,
                  resolveDuplicate: true,
                  entityAId: kept,
                  duplicateStatus: DuplicateCandidateStatus.dismissed,
                ),
              );
              chunkSkipped++;
            case ImportDecision.review:
              throw StateError('لا يمكن اعتماد عنصر ما زال قيد المراجعة.');
          }
        }
        _queueNewEntityRows(batch, newEntities, tagCache, occupiedTagSlugs);
        for (final journal in journals) {
          final candidate = journal.candidate;
          final key = occurrences.next(candidate.row);
          if (journal.action == ImportAction.inserted) {
            for (final id in pending[key] ?? const <String>[]) {
              batch.update('number_triage_items', <String, Object?>{
                'status': 'promoted', 'entity_id': journal.entityId, 'resolved_at_utc': _nowUtc(),
              }, where: "id = ? AND status = 'pending'", whereArgs: [id]);
            }
          }
          _queueJournalItem(
            batch,
            jobId: jobId,
            hash: key,
            incomingName: journal.action == ImportAction.skipped && candidate.matches.isNotEmpty
                ? candidate.row.displayName : null,
            action: journal.action,
            entityId: journal.entityId,
            snapshot: journal.snapshot,
          );
          if (journal.resolveDuplicate) {
            _queueResolveDuplicateRows(
              batch,
              jobId: jobId,
              candidate: journal.candidate,
              entityAId: journal.entityAId,
              status: journal.duplicateStatus,
            );
          }
        }
        await batch.commit(noResult: true);
      });

      inserted += chunkInserted;
      merged += chunkMerged;
      skipped += chunkSkipped;
      overwritten += chunkOverwritten;
      onProgress?.call(
        ImportProgress(
          processed: end,
          total: candidates.length,
          phase: 'إدراج دفعة $end من ${candidates.length}',
        ),
      );
    }

    final outcomes = analysis.breakdown;
    if (inserted != outcomes.newRecords || skipped != outcomes.skipped ||
        merged != outcomes.duplicatesMerged || overwritten != outcomes.duplicatesOverwritten ||
        outcomes.total != job.totalRows) {
      throw StateError('لا تتطابق نتيجة الاستيراد مع المعاينة.');
    }
    // Search rows and the audit event are intentionally deferred until all
    // entity chunks have committed. The FTS path uses one INSERT ... SELECT;
    // the fallback index uses the same set-based statement. This removes the
    // per-contact FTS writes and leaves one import summary event instead of
    // thousands of timeline rows.
    final committedAt = _nowUtc();
    await database.transaction<void>((transaction) async {
      await _syncSearchIndexForImport(transaction, jobId);
      await _queueImportSummaryEvent(transaction, jobId, analysis.totalRows);
      await transaction.update(
        'import_jobs',
        <String, Object?>{
          'status': ImportJobStatus.committed.wireValue,
          'rollback_state': 'idle',
          'inserted_count': inserted,
          'merged_count': merged,
          'skipped_count': skipped,
          'overwritten_count': overwritten,
          'duplicate_skipped_count': analysis.breakdown.duplicatesSkipped,
          'flagged_count': analysis.flaggedCount,
          'committed_at_utc': committedAt,
        },
        where: 'id = ?',
        whereArgs: <Object?>[jobId],
      );
    });
  }

  Future<void> rollback(
    String jobId, {
    ImportProgressCallback? onProgress,
  }) async {
    final job = await findJob(jobId);
    if (job == null) {
      throw StateError('Import job $jobId was not found.');
    }
    if (job.status != ImportJobStatus.committed) {
      throw StateError('لا يمكن التراجع إلا عن عملية استيراد معتمدة.');
    }
    final allItems = await database.query(
      'import_job_items',
      where: 'job_id = ?',
      whereArgs: <Object?>[jobId],
      orderBy: 'created_at_utc ASC, id ASC',
    );
    await _refuseRollbackForMergedEntities(allItems);
    // Legacy jobs have no hashes and never owned queue cleanup. Their source
    // JSON must survive rollback, including after a subsequent recovery.
    if (allItems.any((item) => item['source_row_hash'] != null)) {
      final changed = await database.rawQuery('''
SELECT 1 FROM number_triage_items t WHERE job_id = ? AND status = 'promoted'
AND NOT EXISTS (SELECT 1 FROM import_job_items i WHERE i.job_id = t.job_id
AND i.action = 'inserted' AND i.entity_id = t.entity_id) LIMIT 1
''', [jobId]);
      if (changed.isNotEmpty) throw StateError('تمت معالجة عناصر من الاستيراد لاحقاً؛ لا يمكن التراجع بأمان.');
    }
    final pendingItems = allItems
        .where((item) => (item['rollback_state'] as String? ?? 'pending') != 'processed')
        .toList(growable: false);
    if (pendingItems.isEmpty) {
      await database.transaction<void>((transaction) async {
        await _finishRollback(transaction, jobId, allItems);
      });
      onProgress?.call(
        ImportProgress(
          processed: allItems.length,
          total: allItems.length,
          phase: 'اكتمل التراجع عن الاستيراد',
        ),
      );
      return;
    }

    // This marker is committed before destructive work starts. If the process
    // dies between chunks, the next invocation can distinguish an interrupted
    // rollback from a preview and resume only the pending journal items.
    await database.update(
      'import_jobs',
      <String, Object?>{
        'rollback_state': 'rolling_back',
      },
      where: 'id = ?',
      whereArgs: <Object?>[jobId],
    );
    final allInserted = allItems.isNotEmpty && allItems.every(
      (item) => ImportActionWire.fromWire(item['action'] as String?) == ImportAction.inserted && item['entity_id'] is String,
    );
    if (allInserted) {
      await _rollbackInsertedOnly(jobId, allItems, pendingItems, onProgress);
    } else {
      await _rollbackMixed(jobId, allItems, pendingItems, onProgress);
    }
  }

  Future<void> _refuseRollbackForMergedEntities(
    List<Map<String, Object?>> items,
  ) async {
    final entityIds = items
        .map((item) => item['entity_id'] as String?)
        .whereType<String>()
        .toSet()
        .toList(growable: false);
    for (final chunk in ImportSqlLimits.chunkValues(entityIds)) {
      final placeholders = List<String>.filled(chunk.length, '?').join(', ');
      final rows = await database.rawQuery(
        'SELECT 1 FROM contact_merge_history '
        'WHERE undone_at_utc IS NULL AND '
        '(survivor_entity_id IN ($placeholders) OR absorbed_entity_id IN ($placeholders)) LIMIT 1',
        <Object?>[...chunk, ...chunk],
      );
      if (rows.isNotEmpty) {
        throw StateError(
          'لا يمكن التراجع عن الاستيراد لأن إحدى جهات الاتصال مرتبطة بعملية دمج نشطة. '
          'تراجع عن الدمج أو استعد الجهة المدمجة أولاً ثم أعد المحاولة.',
        );
      }
    }
  }

  Future<void> _rollbackInsertedOnly(
    String jobId,
    List<Map<String, Object?>> allItems,
    List<Map<String, Object?>> pendingItems,
    ImportProgressCallback? onProgress,
  ) async {
    final hasFts5 = await _hasTable(database, 'entities_fts');
    final hasSearchIndex = !hasFts5 && await _hasTable(database, 'entities_search_index');
    const chunkSize = 500;
    var processed = allItems.length - pendingItems.length;
    for (var start = 0; start < pendingItems.length; start += chunkSize) {
      final end = (start + chunkSize) > pendingItems.length ? pendingItems.length : start + chunkSize;
      final chunk = pendingItems.sublist(start, end);
      await database.transaction<void>((transaction) async {
        await _setRollbackOverride(transaction, true);
        try {
          final entityIds = chunk.map((item) => item['entity_id'] as String).toList(growable: false);
          final itemIds = chunk.map((item) => item['id'] as String).toList(growable: false);
          final itemPlaceholders = List<String>.filled(itemIds.length, '?').join(', ');
          final batch = transaction.batch();
          _restoreQueue(batch, entityIds);
          _queueRollbackEntityDeletes(
            batch,
            entityIds,
            hasFts5: hasFts5,
            hasSearchIndex: hasSearchIndex,
          );
          batch.update(
            'import_job_items',
            <String, Object?>{
              'rollback_state': 'processed',
              'rollback_processed_at_utc': _nowUtc(),
            },
            where: 'id IN ($itemPlaceholders) AND rollback_state <> ?',
            whereArgs: <Object?>[...itemIds, 'processed'],
          );
          await batch.commit(noResult: true);
        } finally {
          await _setRollbackOverride(transaction, false);
        }
      });
      processed += chunk.length;
      onProgress?.call(
        ImportProgress(
          processed: processed,
          total: allItems.length,
          phase: 'حذف السجلات الجديدة $processed من ${allItems.length}',
        ),
      );
    }
    await database.transaction<void>((transaction) async {
      await _finishRollback(transaction, jobId, allItems);
    });
  }

  Future<void> _rollbackMixed(
    String jobId,
    List<Map<String, Object?>> allItems,
    List<Map<String, Object?>> pendingItems,
    ImportProgressCallback? onProgress,
  ) async {
    final hasFts5 = await _hasTable(database, 'entities_fts');
    final hasSearchIndex = !hasFts5 && await _hasTable(database, 'entities_search_index');
    // A job can merge more than one source row into the same entity. The
    // first journal snapshot for that entity is the original state, so each
    // retry restores that one snapshot once instead of replaying snapshots in
    // the wrong direction after an interrupted rollback.
    final firstSnapshotByEntity = <String, Map<String, Object?>>{};
    for (final item in allItems) {
      if (ImportActionWire.fromWire(item['action'] as String?) != ImportAction.merged) {
        continue;
      }
      final entityId = item['entity_id'] as String?;
      final snapshotJson = item['snapshot_before_json'] as String?;
      if (entityId == null || snapshotJson == null || snapshotJson.isEmpty || firstSnapshotByEntity.containsKey(entityId)) {
        continue;
      }
      firstSnapshotByEntity[entityId] = jsonDecode(snapshotJson) as Map<String, Object?>;
    }

    const chunkSize = 500;
    var processed = allItems.length - pendingItems.length;
    final restoredEntities = <String>{};
    for (var start = 0; start < pendingItems.length; start += chunkSize) {
      final end = (start + chunkSize) > pendingItems.length ? pendingItems.length : start + chunkSize;
      final chunk = pendingItems.sublist(start, end);
      await database.transaction<void>((transaction) async {
        await _setRollbackOverride(transaction, true);
        try {
          final batch = transaction.batch();
          final insertedIds = <String>[];
          final restoredIds = <String>[];
          for (final item in chunk) {
            final action = ImportActionWire.fromWire(item['action'] as String?);
            final entityId = item['entity_id'] as String?;
            if (action == ImportAction.inserted && entityId != null) {
              insertedIds.add(entityId);
            } else if (action == ImportAction.merged && entityId != null && !restoredEntities.contains(entityId)) {
              final snapshot = firstSnapshotByEntity[entityId];
              if (snapshot != null) {
                _queueRestoreEntitySnapshot(batch, snapshot);
                restoredEntities.add(entityId);
                restoredIds.add(entityId);
              }
            }
          }
          _restoreQueue(batch, insertedIds);
          _queueRollbackEntityDeletes(
            batch,
            insertedIds,
            hasFts5: hasFts5,
            hasSearchIndex: hasSearchIndex,
          );
          _queueRollbackSearchSync(
            batch,
            restoredIds,
            hasFts5: hasFts5,
            hasSearchIndex: hasSearchIndex,
          );
          final itemIds = chunk.map((item) => item['id'] as String).toList(growable: false);
          final itemPlaceholders = List<String>.filled(itemIds.length, '?').join(', ');
          batch.update(
            'import_job_items',
            <String, Object?>{
              'rollback_state': 'processed',
              'rollback_processed_at_utc': _nowUtc(),
            },
            where: 'id IN ($itemPlaceholders) AND rollback_state <> ?',
            whereArgs: <Object?>[...itemIds, 'processed'],
          );
          await batch.commit(noResult: true);
        } finally {
          await _setRollbackOverride(transaction, false);
        }
      });
      processed += chunk.length;
      onProgress?.call(
        ImportProgress(
          processed: processed,
          total: allItems.length,
          phase: 'استعادة السجل السابق $processed من ${allItems.length}',
        ),
      );
    }
    await database.transaction<void>((transaction) async {
      await _finishRollback(transaction, jobId, allItems);
    });
  }

  void _restoreQueue(Batch batch, List<String> ids) {
    for (final chunk in ImportSqlLimits.chunkValues(ids)) {
      final binds = List.filled(chunk.length, '?').join(',');
      batch.update('number_triage_items', <String, Object?>{
        'entity_id': null, 'status': 'pending', 'resolved_at_utc': null,
      }, where: "status = 'promoted' AND entity_id IN ($binds)", whereArgs: chunk);
    }
  }

  void _queueRollbackEntityDeletes(
    Batch batch,
    List<String> entityIds, {
    required bool hasFts5,
    required bool hasSearchIndex,
  }) {
    if (entityIds.isEmpty) {
      return;
    }
    // Delete children explicitly with set-based statements before deleting
    // entities. This keeps rollback fast and avoids asking SQLCipher to run a
    // cascade trigger for every parent row in a 500-row chunk.
    for (final idsChunk in ImportSqlLimits.chunkValues(entityIds)) {
      final placeholders = List<String>.filled(idsChunk.length, '?').join(', ');
      if (hasFts5) {
        batch.delete('entities_fts', where: 'entity_id IN ($placeholders)', whereArgs: idsChunk);
      } else if (hasSearchIndex) {
        batch.delete('entities_search_index', where: 'entity_id IN ($placeholders)', whereArgs: idsChunk);
      }
      for (final table in <String>[
        'timeline_events',
        'phone_ownership_history',
        'entity_life_domains',
        'entity_tags',
        'entity_phones',
        'person_profiles',
      ]) {
        batch.delete(table, where: 'entity_id IN ($placeholders)', whereArgs: idsChunk);
      }
      batch.delete('entities', where: 'id IN ($placeholders)', whereArgs: idsChunk);
    }
  }

  void _queueRollbackSearchSync(
    Batch batch,
    List<String> entityIds, {
    required bool hasFts5,
    required bool hasSearchIndex,
  }) {
    final ids = entityIds.toSet().toList(growable: false);
    if (ids.isEmpty) {
      return;
    }
    for (final idsChunk in ImportSqlLimits.chunkValues(ids)) {
      final placeholders = List<String>.filled(idsChunk.length, '?').join(', ');
      if (hasFts5) {
        batch.delete('entities_fts', where: 'entity_id IN ($placeholders)', whereArgs: idsChunk);
        batch.rawInsert(
          '''
INSERT INTO entities_fts (
  entity_id, display_name, nickname, organization_name, city, notes, tags
)
SELECT
  e.id,
  e.display_name,
  COALESCE(p.nickname, ''),
  COALESCE(p.organization_name, ''),
  COALESCE(p.city, ''),
  e.notes,
  COALESCE((
    SELECT group_concat(t.name, ' ')
    FROM entity_tags et INNER JOIN tags t ON t.id = et.tag_id
    WHERE et.entity_id = e.id
  ), '')
FROM entities e
LEFT JOIN person_profiles p ON p.entity_id = e.id
WHERE e.id IN ($placeholders)
''',
          idsChunk,
        );
        continue;
      }
      if (hasSearchIndex) {
        batch.delete('entities_search_index', where: 'entity_id IN ($placeholders)', whereArgs: idsChunk);
        batch.rawInsert(
          '''
INSERT OR REPLACE INTO entities_search_index (entity_id, search_text, updated_at_utc)
SELECT
  e.id,
  trim(
    COALESCE(e.search_normalized, '') || ' ' ||
    COALESCE(p.given_name, '') || ' ' ||
    COALESCE(p.family_name, '') || ' ' ||
    COALESCE(p.organization_name, '') || ' ' ||
    COALESCE((
      SELECT group_concat(ep.raw_number, ' ')
      FROM entity_phones ep
      WHERE ep.entity_id = e.id AND ep.is_active = 1
    ), '')
  ),
  ?
FROM entities e
LEFT JOIN person_profiles p ON p.entity_id = e.id
WHERE e.id IN ($placeholders)
''',
          <Object?>[_nowUtc(), ...idsChunk],
        );
      }
    }
  }

  void _queueRestoreEntitySnapshot(Batch batch, Map<String, Object?> snapshot) {
    final tablesRaw = snapshot['tables'];
    final entityId = snapshot['entityId'] as String?;
    if (tablesRaw is! Map || entityId == null) return;

    final tables = <String, Object?>{};
    tablesRaw.forEach((key, value) => tables[key.toString()] = value);
    final entityRows = tables['entities'];
    if (entityRows is List && entityRows.isNotEmpty && entityRows.first is Map) {
      final entity = <String, Object?>{};
      (entityRows.first as Map).forEach((key, value) => entity[key.toString()] = value);
      entity.remove('id');
      entity.remove('revision');
      entity.remove('updated_at_utc');
      entity['trust_level'] = migrateLegacyTrustLevelValue(entity['trust_level']);
      batch.update('entities', entity, where: 'id = ?', whereArgs: <Object?>[entityId]);
      batch.rawUpdate(
        'UPDATE entities SET revision = revision + 1, updated_at_utc = ? WHERE id = ?',
        <Object?>[_nowUtc(), entityId],
      );
    }

    for (final table in <String>['entity_life_domains', 'entity_tags', 'person_profiles']) {
      batch.delete(table, where: 'entity_id = ?', whereArgs: <Object?>[entityId]);
    }
    // Phone rows are lifecycle records, not disposable children. Archive any
    // import-added numbers, then restore the snapshot rows in place by ID.
    batch.rawUpdate(
      "UPDATE entity_phones SET is_active = 0, status = 'archived', revision = revision + 1, updated_at_utc = ? WHERE entity_id = ?",
      <Object?>[_nowUtc(), entityId],
    );

    for (final table in <String>[
      'person_profiles',
      'entity_phones',
      'entity_tags',
      'entity_life_domains',
    ]) {
      final rawRows = tables[table];
      if (rawRows is! List) continue;
      for (final rawRow in rawRows) {
        if (rawRow is! Map) continue;
        final row = <String, Object?>{};
        rawRow.forEach((key, value) => row[key.toString()] = value);
        if (table == 'entity_phones') {
          // Keep row identity, append-only ownership history, and a monotonic
          // revision while restoring the pre-import phone state.
          final oldRevision = row['revision'] as int? ?? 1;
          row['revision'] = oldRevision + 1;
          row['updated_at_utc'] = _nowUtc();
          batch.insert('entity_phones', row, conflictAlgorithm: ConflictAlgorithm.replace);
        } else {
          batch.insert(table, row, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }
    }
    // Timeline and ownership history are append-only audit records: rollback
    // never rewrites, replaces, or deletes them.
  }

  Future<void> _finishRollback(
    dynamic transaction,
    String jobId,
    List<Map<String, Object?>> items,
  ) async {
    await _removeOrphanedSearchRows(transaction);
    if (items.any((item) => item['source_row_hash'] != null)) {
      await transaction.delete('number_triage_items', where: 'job_id = ?', whereArgs: [jobId]);
    }
    final rollbackTime = _nowUtc();
    final auditEntity = await _findRollbackAuditEntity(transaction, items);
    final batch = transaction.batch();
    batch.update(
      'duplicate_candidates',
      <String, Object?>{
        'status': DuplicateCandidateStatus.dismissed.wireValue,
        'resolved_at_utc': rollbackTime,
      },
      where: 'job_id = ?',
      whereArgs: <Object?>[jobId],
    );
    batch.update(
      'import_jobs',
      <String, Object?>{
        'status': ImportJobStatus.rolledBack.wireValue,
        'rollback_state': 'completed',
        'rolled_back_at_utc': rollbackTime,
      },
      where: 'id = ?',
      whereArgs: <Object?>[jobId],
    );
    // timeline_events has an entity foreign key. Prefer an active entity from
    // the journal, then use an unrelated surviving entity. Imported records
    // remain archived rather than being hard-deleted, preserving their audit trail.
    if (auditEntity != null) {
      batch.insert('timeline_events', <String, Object?>{
        'id': UuidValue.v4(),
        'entity_id': auditEntity,
        'event_type': 'import_rollback',
        'title': 'التراجع عن استيراد',
        'description': 'تمت إعادة السجلات إلى اللقطة السابقة بعد تراجع المستخدم عن العملية.',
        'occurred_at_utc': rollbackTime,
        'recorded_at_utc': rollbackTime,
        'source': 'import_rollback',
        'is_verified': 1,
      });
    }
    await batch.commit(noResult: true);
  }

  _QueuedImportEntity _buildNewEntity(ImportContactRow row) {
    final entityId = UuidValue.v4();
    final now = _nowUtc();
    final displayName = row.displayName.trim().isEmpty ? 'جهة اتصال مستوردة' : row.displayName.trim();
    final normalizedName = ArabicTextNormalizer.normalize(
      '$displayName ${row.givenName} ${row.familyName} ${row.organization} ${row.notes}',
    );
    final entity = <String, Object?>{
      'id': entityId,
      'entity_type': 'person',
      'display_name': displayName,
      'search_normalized': normalizedName,
      'trust_level': 'unknown',
      'is_archived': 0,
      'notes': row.notes.trim(),
      'created_at_utc': now,
      'updated_at_utc': now,
      'revision': 1,
    };
    final profile = <String, Object?>{
      'entity_id': entityId,
      'given_name': row.givenName,
      'family_name': row.familyName,
      'organization_name': row.organization,
      'email': row.emails.join(', '),
    };
    final phones = <Map<String, Object?>>[];
    final usablePhones = row.phones.where((phone) => !phone.isServiceCode && phone.rawNumber.trim().isNotEmpty).toList(growable: false);
    for (var index = 0; index < usablePhones.length; index++) {
      final phone = usablePhones[index];
      phones.add(<String, Object?>{
        'id': UuidValue.v4(),
        'entity_id': entityId,
        'label': phone.label,
        'raw_number': phone.rawNumber,
        'normalized_e164': phone.normalizedE164,
        'is_primary': index == 0 ? 1 : 0,
        'is_active': 1,
        'position': index,
        'created_at_utc': now,
        'updated_at_utc': now,
      });
    }
    return _QueuedImportEntity(
      id: entityId,
      entity: entity,
      profile: profile,
      phones: phones,
      tagNames: row.tags,
    );
  }

  void _queueNewEntityRows(
    Batch batch,
    List<_QueuedImportEntity> entities,
    Map<String, Map<String, Object?>> tagCache,
    Set<String> occupiedTagSlugs,
  ) {
    _queueMultiRowInsert(
      batch,
      'entities',
      const <String>[
        'id',
        'entity_type',
        'display_name',
        'search_normalized',
        'trust_level',
        'is_archived',
        'notes',
        'created_at_utc',
        'updated_at_utc',
        'revision',
      ],
      entities.map((item) => item.entity).toList(growable: false),
    );
    _queueMultiRowInsert(
      batch,
      'person_profiles',
      const <String>['entity_id', 'given_name', 'family_name', 'organization_name', 'email'],
      entities.map((item) => item.profile).toList(growable: false),
    );
    _queueMultiRowInsert(
      batch,
      'entity_phones',
      const <String>[
        'id',
        'entity_id',
        'label',
        'raw_number',
        'normalized_e164',
        'is_primary',
        'is_active',
        'position',
        'created_at_utc',
        'updated_at_utc',
      ],
      entities.expand((item) => item.phones).toList(growable: false),
    );
    for (final item in entities) {
      _queueTagLinks(batch, item.id, item.tagNames, tagCache, occupiedTagSlugs);
    }
  }

  void _queueMultiRowInsert(
    Batch batch,
    String table,
    List<String> columns,
    List<Map<String, Object?>> rows,
  ) {
    if (rows.isEmpty) {
      return;
    }
    final rowsPerStatement = ImportSqlLimits.rowsPerInsertStatement(columns.length, rows.length);
    final rowPlaceholder = '(${List<String>.filled(columns.length, '?').join(', ')})';
    for (final slice in ImportSqlLimits.chunkValues(rows, maxItems: rowsPerStatement)) {
      final arguments = <Object?>[];
      for (final row in slice) {
        for (final column in columns) {
          arguments.add(row[column]);
        }
      }
      batch.rawInsert(
        'INSERT INTO $table (${columns.join(', ')}) VALUES ${List<String>.filled(slice.length, rowPlaceholder).join(', ')}',
        arguments,
      );
    }
  }

  void _queueJournalItem(
    Batch batch, {
    required String jobId,
    required String hash,
    required String? incomingName,
    required ImportAction action,
    required String? entityId,
    required Map<String, Object?>? snapshot,
  }) {
    batch.insert('import_job_items', <String, Object?>{
      'id': UuidValue.v4(),
      'job_id': jobId,
      'source_row_hash': hash,
      'incoming_name': incomingName,
      'action': action.wireValue,
      'entity_id': entityId,
      'snapshot_before_json': snapshot == null ? null : jsonEncode(snapshot),
      'created_at_utc': _nowUtc(),
    });
  }

  void _queueResolveDuplicateRows(
    Batch batch, {
    required String jobId,
    required ImportCandidate candidate,
    required String? entityAId,
    required DuplicateCandidateStatus status,
  }) {
    batch.update(
      'duplicate_candidates',
      <String, Object?>{
        'entity_a_id': entityAId,
        'status': status.wireValue,
        'resolved_at_utc': _nowUtc(),
      },
      where: 'job_id = ? AND source_candidate_id = ?',
      whereArgs: <Object?>[jobId, candidate.candidateId],
    );
  }

  Future<void> _syncSearchIndexForImport(dynamic executor, String jobId) async {
    const sourceFilter =
        'entity_id IN (SELECT entity_id FROM import_job_items WHERE job_id = ? AND action IN (?, ?) AND entity_id IS NOT NULL)';
    final sourceArgs = <Object?>[
      jobId,
      ImportAction.inserted.wireValue,
      ImportAction.merged.wireValue,
    ];
    if (await _hasTable(executor, 'entities_fts')) {
      await executor.delete(
        'entities_fts',
        where: sourceFilter,
        whereArgs: sourceArgs,
      );
      await executor.execute(
        '''
INSERT INTO entities_fts (
  entity_id, display_name, nickname, organization_name, city, notes, tags
)
SELECT DISTINCT
  e.id,
  e.display_name,
  COALESCE(p.nickname, ''),
  COALESCE(p.organization_name, ''),
  COALESCE(p.city, ''),
  e.notes,
  COALESCE((
    SELECT group_concat(t.name, ' ')
    FROM entity_tags et INNER JOIN tags t ON t.id = et.tag_id
    WHERE et.entity_id = e.id
  ), '')
FROM entities e
INNER JOIN import_job_items ji ON ji.entity_id = e.id
LEFT JOIN person_profiles p ON p.entity_id = e.id
WHERE ji.job_id = ? AND ji.action IN (?, ?)
''',
        sourceArgs,
      );
      return;
    }
    if (!await _hasTable(executor, 'entities_search_index')) {
      return;
    }
    await executor.delete(
      'entities_search_index',
      where: sourceFilter,
      whereArgs: sourceArgs,
    );
    await executor.execute(
      '''
INSERT OR REPLACE INTO entities_search_index (entity_id, search_text, updated_at_utc)
SELECT DISTINCT
  e.id,
  trim(
    COALESCE(e.search_normalized, '') || ' ' ||
    COALESCE(p.given_name, '') || ' ' ||
    COALESCE(p.family_name, '') || ' ' ||
    COALESCE(p.organization_name, '') || ' ' ||
    COALESCE((
      SELECT group_concat(ep.raw_number, ' ')
      FROM entity_phones ep
      WHERE ep.entity_id = e.id AND ep.is_active = 1
    ), '')
  ),
  ?
FROM entities e
INNER JOIN import_job_items ji ON ji.entity_id = e.id
LEFT JOIN person_profiles p ON p.entity_id = e.id
WHERE ji.job_id = ? AND ji.action IN (?, ?)
''',
      <Object?>[_nowUtc(), ...sourceArgs],
    );
  }

  Future<void> _queueImportSummaryEvent(
    dynamic executor,
    String jobId,
    int totalRows,
  ) async {
    final anchors = (await executor.query(
      'import_job_items',
      columns: <String>['entity_id'],
      where: 'job_id = ? AND entity_id IS NOT NULL',
      whereArgs: <Object?>[jobId],
      orderBy: 'created_at_utc ASC, id ASC',
      limit: 1,
    ) as List).cast<Map<String, Object?>>();
    if (anchors.isEmpty) {
      return;
    }
    final now = _nowUtc();
    final batch = executor.batch();
    batch.insert('timeline_events', <String, Object?>{
      'id': UuidValue.v4(),
      'entity_id': anchors.single['entity_id'],
      'event_type': 'import_summary',
      'title': 'استيراد سجلات محلي',
      'description': 'import:$jobId rows:$totalRows',
      'occurred_at_utc': now,
      'recorded_at_utc': now,
      'source': 'import',
      'is_verified': 1,
    });
    await batch.commit(noResult: true);
  }

  void _queueMergeIntoExisting(
    Batch batch,
    String entityId,
    ImportContactRow row,
    Map<String, Object?> projectedSnapshot,
    Map<String, Map<String, Object?>> tagCache,
    Set<String> occupiedTagSlugs,
  ) {
    final tables = _mutableSnapshotTables(projectedSnapshot);
    final entityRows = tables['entities'] ?? <Map<String, Object?>>[];
    if (entityRows.isEmpty) {
      throw StateError('لا يمكن دمج سجل غير موجود: $entityId');
    }
    final existing = entityRows.single;
    final now = _nowUtc();
    final oldName = existing['display_name'] as String? ?? '';
    final incomingName = row.displayName.trim();
    final shouldUpdateName = oldName.trim().isEmpty && incomingName.isNotEmpty;
    final entityValues = <String, Object?>{
      if (shouldUpdateName) 'display_name': incomingName,
      'notes': _mergeText(existing['notes'] as String? ?? '', row.notes),
      'updated_at_utc': now,
      'revision': (existing['revision'] as int? ?? 1) + 1,
    };
    batch.update(
      'entities',
      entityValues,
      where: 'id = ?',
      whereArgs: <Object?>[entityId],
    );
    existing.addAll(entityValues);

    final profileRows = tables['person_profiles'] ?? <Map<String, Object?>>[];
    final profile = profileRows.isEmpty ? const <String, Object?>{} : profileRows.single;
    final profileValues = <String, Object?>{
      'entity_id': entityId,
      'given_name': _preferExisting(profile['given_name'] as String?, row.givenName),
      'family_name': _preferExisting(profile['family_name'] as String?, row.familyName),
      'organization_name': _preferExisting(profile['organization_name'] as String?, row.organization),
    };
    if (profileRows.isEmpty) {
      batch.insert('person_profiles', profileValues);
      profileRows.add(Map<String, Object?>.from(profileValues));
    } else {
      final updateValues = Map<String, Object?>.from(profileValues)..remove('entity_id');
      batch.update(
        'person_profiles',
        updateValues,
        where: 'entity_id = ?',
        whereArgs: <Object?>[entityId],
      );
      profileRows.single.addAll(updateValues);
    }

    final phoneRows = tables['entity_phones'] ?? <Map<String, Object?>>[];
    final existingPhones = phoneRows
        .where((phone) => (phone['is_active'] as int? ?? 1) == 1)
        .map((phone) => phone['normalized_e164'] as String? ?? '')
        .toSet();
    final missing = <Map<String, Object?>>[];
    var position = phoneRows.fold<int>(
          -1,
          (max, phone) => (phone['position'] as int? ?? -1) > max ? (phone['position'] as int? ?? -1) : max,
        ) +
        1;
    for (final phone in row.phones) {
      if (phone.normalizedE164.isEmpty || !existingPhones.add(phone.normalizedE164)) {
        continue;
      }
      final values = <String, Object?>{
        'id': UuidValue.v4(),
        'entity_id': entityId,
        'label': phone.label,
        'raw_number': phone.rawNumber,
        'normalized_e164': phone.normalizedE164,
        'is_primary': 0,
        'is_active': 1,
        'position': position++,
        'created_at_utc': now,
        'updated_at_utc': now,
      };
      missing.add(values);
      phoneRows.add(values);
    }
    _queueMultiRowInsert(
      batch,
      'entity_phones',
      const <String>[
        'id',
        'entity_id',
        'label',
        'raw_number',
        'normalized_e164',
        'is_primary',
        'is_active',
        'position',
        'created_at_utc',
        'updated_at_utc',
      ],
      missing,
    );
    _queueTagLinks(batch, entityId, row.tags, tagCache, occupiedTagSlugs);
    if (shouldUpdateName && oldName != incomingName) {
      final history = <String, Object?>{
        'id': UuidValue.v4(),
        'normalized_e164': row.phones.firstOrNull?.normalizedE164 ?? '',
        'entity_id': entityId,
        'previous_display_name': oldName,
        'new_display_name': incomingName,
        'change_type': 'rename',
        'changed_at_utc': now,
        'occurred_at_utc': now,
        'recorded_at_utc': now,
        'reason': 'تأكيد دمج سجل مستورد من قبل المستخدم.',
      };
      batch.insert('phone_ownership_history', history);
      tables['phone_ownership_history']!.add(history);
    }
    // Timeline is intentionally not written per merge. The commit path adds
    // one FK-safe import summary event after every chunk has completed.
  }

  void _queueTagLinks(
    Batch batch,
    String entityId,
    List<String> names,
    Map<String, Map<String, Object?>> tagCache,
    Set<String> occupiedTagSlugs,
  ) {
    final seen = <String>{};
    for (final rawName in names) {
      final name = rawName.trim();
      final normalized = ArabicTextNormalizer.normalizeForComparison(name);
      if (normalized.isEmpty || !seen.add(normalized)) continue;
      var tag = tagCache[normalized];
      if (tag == null) {
        final id = UuidValue.stable('import-tag-$normalized');
        final slug = TagSlugger.create(name, occupiedTagSlugs);
        occupiedTagSlugs.add(slug);
        tag = <String, Object?>{'id': id, 'name': name, 'slug': slug};
        tagCache[normalized] = tag;
        batch.rawInsert(
          'INSERT OR IGNORE INTO tags '
          '(id, name, slug, color_hex, icon_key, is_system, created_at_utc, updated_at_utc) '
          'VALUES (?, ?, ?, ?, ?, 0, ?, ?)',
          <Object?>[id, name, slug, '#0D7A6F', 'label', _nowUtc(), _nowUtc()],
        );
      }
      batch.rawInsert(
        'INSERT OR IGNORE INTO entity_tags (entity_id, tag_id) VALUES (?, ?)',
        <Object?>[entityId, tag['id']],
      );
    }
  }

  void _queueOverwriteIntoExisting(
    Batch batch,
    String entityId,
    ImportContactRow row,
    Map<String, Object?> projectedSnapshot,
    Map<String, Map<String, Object?>> tagCache,
    Set<String> occupiedTagSlugs,
  ) {
    final tables = _mutableSnapshotTables(projectedSnapshot);
    final entityRows = tables['entities'] ?? <Map<String, Object?>>[];
    if (entityRows.isEmpty) {
      throw StateError('لا يمكن استبدال سجل غير موجود: $entityId');
    }
    final existing = entityRows.single;
    final now = _nowUtc();
    final incomingName = row.displayName.trim();
    final displayName = incomingName.isEmpty
        ? (existing['display_name'] as String? ?? '')
        : incomingName;
    final entityValues = <String, Object?>{
      'display_name': displayName,
      'search_normalized': ArabicTextNormalizer.normalize(
        '$displayName ${row.givenName} ${row.familyName} ${row.organization} ${row.notes}',
      ),
      'notes': row.notes.trim(),
      'updated_at_utc': now,
      'revision': (existing['revision'] as int? ?? 1) + 1,
    };
    batch.update('entities', entityValues, where: 'id = ?', whereArgs: <Object?>[entityId]);
    existing.addAll(entityValues);

    final profileRows = tables['person_profiles'] ?? <Map<String, Object?>>[];
    final profileValues = <String, Object?>{
      'entity_id': entityId,
      'given_name': row.givenName.trim(),
      'family_name': row.familyName.trim(),
      'nickname': '',
      'organization_name': row.organization.trim(),
      'job_title': '',
      'city': '',
      'known_since_utc': null,
      'met_at': null,
    };
    if (profileRows.isEmpty) {
      batch.insert('person_profiles', profileValues);
      profileRows.add(Map<String, Object?>.from(profileValues));
    } else {
      final updateValues = Map<String, Object?>.from(profileValues)..remove('entity_id');
      batch.update(
        'person_profiles',
        updateValues,
        where: 'entity_id = ?',
        whereArgs: <Object?>[entityId],
      );
      profileRows.single.addAll(updateValues);
    }

    final phoneRows = tables['entity_phones'] ?? <Map<String, Object?>>[];
    batch.update(
      'entity_phones',
      <String, Object?>{'is_active': 0, 'updated_at_utc': now},
      where: 'entity_id = ? AND is_active = 1',
      whereArgs: <Object?>[entityId],
    );
    for (final phoneRow in phoneRows) {
      if ((phoneRow['is_active'] as int? ?? 1) == 1) {
        phoneRow['is_active'] = 0;
      }
    }
    final usable = row.phones
        .where((phone) => phone.normalizedE164.isNotEmpty && !phone.isServiceCode)
        .toList(growable: false);
    final newPhones = <Map<String, Object?>>[];
    for (var index = 0; index < usable.length; index++) {
      final phone = usable[index];
      final values = <String, Object?>{
        'id': UuidValue.v4(),
        'entity_id': entityId,
        'label': phone.label.trim().isEmpty ? 'mobile' : phone.label.trim(),
        'raw_number': phone.rawNumber,
        'normalized_e164': phone.normalizedE164,
        'is_primary': index == 0 ? 1 : 0,
        'is_active': 1,
        'position': index,
        'created_at_utc': now,
        'updated_at_utc': now,
      };
      newPhones.add(values);
      phoneRows.add(values);
    }
    _queueMultiRowInsert(
      batch,
      'entity_phones',
      const <String>[
        'id',
        'entity_id',
        'label',
        'raw_number',
        'normalized_e164',
        'is_primary',
        'is_active',
        'position',
        'created_at_utc',
        'updated_at_utc',
      ],
      newPhones,
    );

    batch.delete('entity_tags', where: 'entity_id = ?', whereArgs: <Object?>[entityId]);
    tables.putIfAbsent('entity_tags', () => <Map<String, Object?>>[]).clear();
    _queueTagLinks(batch, entityId, row.tags, tagCache, occupiedTagSlugs);
  }

  Future<Map<String, Map<String, Object?>>> _loadEntitySnapshots(
    dynamic transaction,
    Iterable<String> entityIds,
  ) async {
    final ids = entityIds.toSet().toList(growable: false);
    if (ids.isEmpty) {
      return <String, Map<String, Object?>>{};
    }
    final tablesByEntity = <String, Map<String, Object?>>{};
    for (final id in ids) {
      tablesByEntity[id] = <String, Object?>{
        'entityId': id,
        'tables': <String, List<Map<String, Object?>>>{
          for (final table in <String>[
            'entities',
            'person_profiles',
            'entity_phones',
            'entity_tags',
            'entity_life_domains',
            'phone_ownership_history',
            'timeline_events',
          ])
            table: <Map<String, Object?>>[],
        },
      };
    }
    for (final idsChunk in ImportSqlLimits.chunkValues(ids)) {
      final placeholders = List<String>.filled(idsChunk.length, '?').join(', ');
      for (final table in <String>[
        'entities',
        'person_profiles',
        'entity_phones',
        'entity_tags',
        'entity_life_domains',
        'phone_ownership_history',
        'timeline_events',
      ]) {
        final where = table == 'entities' ? 'id IN ($placeholders)' : 'entity_id IN ($placeholders)';
        final rows = (await transaction.query(table, where: where, whereArgs: idsChunk) as List).cast<Map<String, Object?>>();
        for (final rawRow in rows) {
          final id = (table == 'entities' ? rawRow['id'] : rawRow['entity_id']) as String?;
          if (id == null) {
            continue;
          }
          final snapshotTables = (tablesByEntity[id]!['tables'] as Map<String, List<Map<String, Object?>>>);
          snapshotTables[table]!.add(Map<String, Object?>.from(rawRow));
        }
      }
    }
    return tablesByEntity;
  }

  Map<String, Object?> _cloneImportSnapshot(Map<String, Object?> snapshot) {
    final clonedTables = <String, List<Map<String, Object?>>>{};
    final tables = _mutableSnapshotTables(snapshot);
    for (final entry in tables.entries) {
      clonedTables[entry.key] = entry.value.map((row) => Map<String, Object?>.from(row)).toList(growable: true);
    }
    return <String, Object?>{
      'entityId': snapshot['entityId'],
      'tables': clonedTables,
    };
  }

  Map<String, List<Map<String, Object?>>> _mutableSnapshotTables(Map<String, Object?> snapshot) {
    final rawTables = snapshot['tables'];
    final tables = <String, List<Map<String, Object?>>>{};
    if (rawTables is Map) {
      rawTables.forEach((key, value) {
        final rows = <Map<String, Object?>>[];
        if (value is List) {
          for (final rawRow in value) {
            if (rawRow is Map) {
              final row = <String, Object?>{};
              rawRow.forEach((rowKey, rowValue) {
                row[rowKey.toString()] = rowValue;
              });
              rows.add(row);
            }
          }
        }
        tables[key.toString()] = rows;
      });
    }
    for (final table in <String>[
      'entities',
      'person_profiles',
      'entity_phones',
      'entity_tags',
      'entity_life_domains',
      'phone_ownership_history',
      'timeline_events',
    ]) {
      tables.putIfAbsent(table, () => <Map<String, Object?>>[]);
    }
    snapshot['tables'] = tables;
    return tables;
  }

  Future<void> _setRollbackOverride(dynamic executor, bool enabled) async {
    await executor.insert(
      'app_settings',
      <String, Object?>{
        'key': 'allow_append_only_rollback',
        'value': enabled ? '1' : '0',
        'updated_at_utc': _nowUtc(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> _removeOrphanedSearchRows(dynamic executor) async {
    if (await _hasTable(executor, 'entities_fts')) {
      await executor.delete(
        'entities_fts',
        where: 'entity_id NOT IN (SELECT id FROM entities)',
      );
    }
    if (await _hasTable(executor, 'entities_search_index')) {
      await executor.delete(
        'entities_search_index',
        where: 'entity_id NOT IN (SELECT id FROM entities)',
      );
    }
  }

  Future<bool> _hasTable(dynamic executor, String name) async {
    final rows = (await executor.rawQuery(
      "SELECT name FROM sqlite_master WHERE type IN ('table', 'virtual table') AND name = ?",
      <Object?>[name],
    ) as List);
    return rows.isNotEmpty;
  }

  Future<String?> _findRollbackAuditEntity(
    dynamic executor,
    List<Map<String, Object?>> items,
  ) async {
    // Prefer an active entity from the journal, but do it in bounded IN
    // queries so large jobs do not recreate per-ID method-channel latency.
    final candidateIds = items
        .map((item) => item['entity_id'] as String?)
        .whereType<String>()
        .toSet()
        .toList(growable: false);
    for (final chunk in ImportSqlLimits.chunkValues(candidateIds)) {
      final placeholders = List<String>.filled(chunk.length, '?').join(', ');
      final rows = (await executor.query(
        'entities',
        columns: <String>['id'],
        where: 'id IN ($placeholders) AND is_archived = 0',
        whereArgs: chunk,
        limit: 1,
      ) as List).cast<Map<String, Object?>>();
      if (rows.isNotEmpty) {
        return rows.single['id'] as String?;
      }
    }
    final survivors = (await executor.query(
      'entities',
      columns: <String>['id'],
      where: 'is_archived = 0',
      orderBy: 'updated_at_utc DESC, id DESC',
      limit: 1,
    ) as List).cast<Map<String, Object?>>();
    return survivors.isEmpty ? null : survivors.single['id'] as String?;
  }

  String _preferExisting(String? current, String incoming) {
    final existing = current?.trim() ?? '';
    return existing.isEmpty ? incoming.trim() : existing;
  }

  String _mergeText(String current, String incoming) {
    final old = current.trim();
    final next = incoming.trim();
    if (next.isEmpty || old == next) {
      return old;
    }
    if (old.isEmpty) {
      return next;
    }
    return '$old\n$next';
  }

  String _nowUtc() => DateTime.now().toUtc().toIso8601String();
}

class _QueuedImportEntity {
  final String id;
  final Map<String, Object?> entity;
  final Map<String, Object?> profile;
  final List<Map<String, Object?>> phones;
  final List<String> tagNames;

  const _QueuedImportEntity({
    required this.id,
    required this.entity,
    required this.profile,
    required this.phones,
    required this.tagNames,
  });
}

class _QueuedImportJournal {
  final ImportCandidate candidate;
  final ImportAction action;
  final String? entityId;
  final Map<String, Object?>? snapshot;
  final bool resolveDuplicate;
  final String? entityAId;
  final DuplicateCandidateStatus duplicateStatus;

  const _QueuedImportJournal({
    required this.candidate,
    required this.action,
    required this.entityId,
    required this.snapshot,
    required this.resolveDuplicate,
    required this.entityAId,
    required this.duplicateStatus,
  });
}

extension _ImportFirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
