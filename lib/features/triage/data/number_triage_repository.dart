import 'dart:convert';

import 'package:sqflite_sqlcipher/sqflite.dart';

import '../../../core/identity/uuid_value.dart';
import '../../../core/storage/search_index_sync.dart';
import '../../../core/text/arabic_text_normalizer.dart';
import '../../import/data/import_parsers.dart';
import '../../import/data/import_repository.dart';
import '../../import/domain/import_models.dart';
import '../domain/triage_models.dart';

abstract class NumberTriageRepository {
  Future<List<NumberTriageItem>> list(TriageIssueFilter filter);

  Future<String> promote(String id, {String? editedRawNumber});

  Future<void> linkToExisting(String id, String entityId, {String? editedRawNumber});

  Future<int> deleteMany(Iterable<String> ids);

  Future<void> chooseService(String id, ServiceChoice choice);

  Future<int> pendingCount();
}

/// SQLCipher-backed review queue. Promotion and bulk deletion happen inside a
/// transaction and refresh/clean the search index through the same atomic
/// executor, so FTS5 can never point at a deleted or stale entity.
class SqlcipherNumberTriageRepository implements NumberTriageRepository {
  final Database database;
  final String defaultCountryCode;

  const SqlcipherNumberTriageRepository(
    this.database, {
    this.defaultCountryCode = '+967',
  });

  @override
  Future<List<NumberTriageItem>> list(TriageIssueFilter filter) async {
    final where = <String>[
      'status = ?',
      '(entity_id IS NULL OR entity_id IN (SELECT id FROM entities WHERE merged_into_entity_id IS NULL))',
    ];
    final args = <Object?>[TriageItemStatus.pending.wireValue];
    where.add('service_choice = ?');
    args.add(ServiceChoice.values.any((choice) => choice.name == filter.name) ? filter.name : '');
    final issueType = filter.issueType;
    if (issueType != null) {
      where.add('issue_type = ?');
      args.add(issueType.wireValue);
    }
    final rows = await database.query(
      'number_triage_items',
      where: where.join(' AND '),
      whereArgs: args,
      orderBy: 'created_at_utc DESC, id ASC',
    );
    return rows.map(NumberTriageItem.fromRow).toList(growable: false);
  }

  @override
  Future<void> chooseService(String id, ServiceChoice choice) async {
    final changed = await database.update('number_triage_items', {'service_choice': choice.name},
        where: "id = ? AND status = 'pending' AND issue_type = 'service_code'", whereArgs: [id]);
    if (changed != 1) throw StateError('لم يعد العنصر متاحاً');
  }

  @override
  Future<int> pendingCount() async {
    final rows = await database.rawQuery(
      "SELECT COUNT(*) AS count FROM number_triage_items WHERE status = ? AND service_choice = '' AND "
      '(entity_id IS NULL OR entity_id IN (SELECT id FROM entities WHERE merged_into_entity_id IS NULL))',
      <Object?>[TriageItemStatus.pending.wireValue],
    );
    return rows.single['count'] as int? ?? 0;
  }

  @override
  Future<String> promote(String id, {String? editedRawNumber}) async {
    final rows = await database.query(
      'number_triage_items',
      where: 'id = ?',
      whereArgs: <Object?>[id],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw StateError('عنصر الفرز $id غير موجود.');
    }
    final item = NumberTriageItem.fromRow(rows.single);
    if (item.status != TriageItemStatus.pending) {
      throw StateError('تمت معالجة عنصر الفرز مسبقاً: $id');
    }
    final rawNumber = (editedRawNumber ?? item.rawNumber).trim();
    final phoneValue = ImportParsers.phoneValue(
      rawNumber,
      defaultCountryCode: defaultCountryCode,
    );
    if (phoneValue.isServiceCode ||
        phoneValue.isIncomplete ||
        phoneValue.normalizedE164.isEmpty) {
      throw const FormatException(
        'الرقم ما زال غير صالح؛ أدخل أرقاماً كاملة أو أضف رمز الدولة ثم أعد المحاولة.',
      );
    }
    final sourceRow = _sourceRow(item);
    final displayName = sourceRow.displayName.trim().isEmpty
        ? 'جهة اتصال مُرقّاة'
        : sourceRow.displayName.trim();
    final now = DateTime.now().toUtc().toIso8601String();
    final entityId = UuidValue.v4();
    final usablePhones = <ImportPhoneValue>[phoneValue];
    for (final phone in sourceRow.phones) {
      final alreadyAdded = usablePhones.any(
        (candidate) => candidate.normalizedE164 == phone.normalizedE164,
      );
      if (!phone.isServiceCode &&
          !phone.isIncomplete &&
          phone.normalizedE164.isNotEmpty &&
          !alreadyAdded) {
        usablePhones.add(phone);
      }
    }

    await database.transaction<void>((transaction) async {
      await transaction.insert('entities', <String, Object?>{
        'id': entityId,
        'entity_type': 'person',
        'display_name': displayName,
        'search_normalized': ArabicTextNormalizer.normalize(
          '$displayName ${sourceRow.givenName} ${sourceRow.familyName} '
          '${sourceRow.organization} ${sourceRow.notes}',
        ),
        'trust_level': 'unknown',
        'is_archived': 0,
        'notes': sourceRow.notes.trim(),
        'created_at_utc': now,
        'updated_at_utc': now,
        'revision': 1,
      });
      await transaction.insert('person_profiles', <String, Object?>{
        'entity_id': entityId,
        'given_name': sourceRow.givenName.trim(),
        'family_name': sourceRow.familyName.trim(),
        'nickname': '',
        'organization_name': sourceRow.organization.trim(),
        'job_title': '',
        'city': '',
      });
      for (var index = 0; index < usablePhones.length; index++) {
        final phone = usablePhones[index];
        await transaction.insert('entity_phones', <String, Object?>{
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
        });
      }
      await transaction.insert('timeline_events', <String, Object?>{
        'id': UuidValue.v4(),
        'entity_id': entityId,
        'event_type': 'triage_promoted',
        'title': 'ترقية رقم من مركز الفرز',
        'description': 'راجع المستخدم الرقم وأكّد إضافته إلى جهات الاتصال النشطة.',
        'occurred_at_utc': now,
        'recorded_at_utc': now,
        'source': 'number_triage',
        'is_verified': 1,
      });
      await transaction.update(
        'number_triage_items',
        <String, Object?>{
          'raw_number': rawNumber,
          'normalized_e164': phoneValue.normalizedE164,
          'status': TriageItemStatus.promoted.wireValue,
          'entity_id': entityId,
          'resolved_at_utc': now,
        },
        where: 'id = ? AND status = ?',
        whereArgs: <Object?>[id, TriageItemStatus.pending.wireValue],
      );
      await SearchIndexSynchronizer.refresh(transaction, <String>[entityId]);
    });
    return entityId;
  }

  @override
  Future<void> linkToExisting(
    String id,
    String entityId, {
    String? editedRawNumber,
  }) async {
    final itemRows = await database.query(
      'number_triage_items',
      where: 'id = ? AND status = ?',
      whereArgs: <Object?>[id, TriageItemStatus.pending.wireValue],
      limit: 1,
    );
    if (itemRows.isEmpty) throw StateError('عنصر الفرز غير موجود أو تمت معالجته.');
    final item = NumberTriageItem.fromRow(itemRows.single);
    final rawNumber = (editedRawNumber ?? item.rawNumber).trim();
    final phone = ImportParsers.phoneValue(rawNumber, defaultCountryCode: defaultCountryCode);
    if (phone.isServiceCode || phone.isIncomplete || phone.normalizedE164.isEmpty) {
      throw const FormatException('صحح الرقم أولاً؛ لا يمكن ربط كود خدمة أو رقم غير مكتمل بشخص.');
    }
    final now = DateTime.now().toUtc().toIso8601String();
    await database.transaction<void>((transaction) async {
      final targetRows = await transaction.query(
        'entities',
        columns: <String>['display_name', 'revision'],
        where: 'id = ? AND merged_into_entity_id IS NULL AND is_archived = 0',
        whereArgs: <Object?>[entityId],
        limit: 1,
      );
      if (targetRows.isEmpty) throw StateError('الشخص المحدد غير موجود أو غير نشط.');
      final duplicateRows = await transaction.query(
        'entity_phones',
        columns: <String>['id'],
        where: 'entity_id = ? AND normalized_e164 = ? AND is_active = 1',
        whereArgs: <Object?>[entityId, phone.normalizedE164],
        limit: 1,
      );
      if (duplicateRows.isNotEmpty) throw StateError('الرقم مرتبط بهذا الشخص مسبقاً.');
      final displayName = targetRows.single['display_name'] as String? ?? '';
      final phoneId = UuidValue.v4();
      await transaction.insert('entity_phones', <String, Object?>{
        'id': phoneId,
        'entity_id': entityId,
        'label': 'mobile',
        'raw_number': rawNumber,
        'normalized_e164': phone.normalizedE164,
        'phone_type': 'personal',
        'is_primary': 0,
        'is_active': 1,
        'status': 'active',
        'position': 0,
        'created_at_utc': now,
        'updated_at_utc': now,
      });
      await transaction.insert('phone_ownership_history', <String, Object?>{
        'id': UuidValue.v4(),
        'normalized_e164': phone.normalizedE164,
        'entity_id': entityId,
        'previous_display_name': '',
        'new_display_name': displayName,
        'change_type': 'ownership_transfer',
        'changed_at_utc': now,
        'occurred_at_utc': now,
        'recorded_at_utc': now,
        'reason': 'ربط رقم من قائمة الفرز بالشخص المحدد يدوياً.',
      });
      await transaction.insert('phone_identity_history', <String, Object?>{
        'id': UuidValue.v4(),
        'normalized_number': phone.normalizedE164,
        'previous_entity_id': null,
        'previous_owner_name': '',
        'current_entity_id': entityId,
        'current_owner_name': displayName,
        'changed_at': now,
        'reason': 'ربط رقم غير مرتبط بشخص بعد تأكيد المستخدم.',
        'source': 'number_triage',
      });
      await transaction.update('entities', <String, Object?>{
        'revision': (targetRows.single['revision'] as int? ?? 1) + 1,
        'updated_at_utc': now,
      }, where: 'id = ?', whereArgs: <Object?>[entityId]);
      await transaction.update('number_triage_items', <String, Object?>{
        'raw_number': rawNumber,
        'normalized_e164': phone.normalizedE164,
        'status': TriageItemStatus.promoted.wireValue,
        'entity_id': entityId,
        'resolved_at_utc': now,
      }, where: 'id = ?', whereArgs: <Object?>[id]);
      await transaction.insert('timeline_events', <String, Object?>{
        'id': UuidValue.v4(),
        'entity_id': entityId,
        'event_type': 'triage_number_linked',
        'title': 'ربط رقم بجهة اتصال',
        'description': 'تم ربط رقم بعد تأكيد المستخدم.',
        'occurred_at_utc': now,
        'recorded_at_utc': now,
        'source': 'number_triage',
        'is_verified': 1,
      });
      await SearchIndexSynchronizer.refresh(transaction, <String>[entityId]);
    });
  }

  @override
  Future<int> deleteMany(Iterable<String> ids) async {
    final uniqueIds = ids.toSet().toList(growable: false);
    if (uniqueIds.isEmpty) {
      return 0;
    }
    var processed = 0;
    final now = DateTime.now().toUtc().toIso8601String();
    await database.transaction<void>((transaction) async {
      for (final chunk in ImportSqlLimits.chunkValues(uniqueIds)) {
        final placeholders = List<String>.filled(chunk.length, '?').join(', ');
        final batch = transaction.batch();
        batch.update(
          'number_triage_items',
          <String, Object?>{
            'status': TriageItemStatus.deleted.wireValue,
            'resolved_at_utc': now,
          },
          where: 'id IN ($placeholders) AND status = ?',
          whereArgs: <Object?>[...chunk, TriageItemStatus.pending.wireValue],
        );
        await batch.commit(noResult: true);
        processed += chunk.length;
      }
      await SearchIndexSynchronizer.removeOrphans(transaction);
    });
    return processed;
  }

  ImportContactRow _sourceRow(NumberTriageItem item) {
    final raw = item.sourceRowJson;
    if (raw == null || raw.isEmpty) {
      return ImportContactRow(rowNumber: 0, displayName: item.displayName);
    }
    final decoded = jsonDecode(raw) as Map<dynamic, dynamic>;
    return ImportContactRow.fromJson(
      decoded.map((key, value) => MapEntry<String, Object?>(key.toString(), value)),
    );
  }
}
