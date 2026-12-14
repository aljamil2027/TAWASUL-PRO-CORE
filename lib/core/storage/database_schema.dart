import 'package:sqflite_sqlcipher/sqflite.dart';

import '../identity/tag_slugger.dart';
import '../identity/uuid_value.dart';
import '../phone/phone_number_normalizer.dart';
import '../text/arabic_text_normalizer.dart';

/// SQLite schema for the PIOS hybrid identity layer.
///
/// The current physical SQLite version is 4. In the product migration
/// language the legacy contacts schema is v1, the Sprint 2 hybrid identity
/// schema is v2, and the Sprint 3 import/duplicate schema is v3. The upgrade
/// path accepts all shipped forms and keeps the v2 data in the same transaction.
class DatabaseSchema {
  /// SQLite user_version 4 contains the logical Sprint 3 schema (v3).
  /// The previous release stored the PIOS identity schema as logical v2 at
  /// SQLite user_version 3, so the physical version is kept separate from
  /// the product migration name.
  static const version = 4;
  static const hybridSchemaVersion = 2;
  static const importSchemaVersion = 3;
  static const legacyContactsSchemaVersion = 1;

  static const createSystemProbeSql = '''
CREATE TABLE IF NOT EXISTS system_probe (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  value TEXT NOT NULL,
  updated_at TEXT NOT NULL
)
''';

  // Legacy v1 definitions remain public so migration tests can construct a
  // realistic pre-Sprint-2 database without importing application internals.
  static const createContactsSql = '''
CREATE TABLE IF NOT EXISTS contacts (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  display_name TEXT NOT NULL,
  given_name TEXT,
  family_name TEXT,
  organization TEXT,
  category TEXT,
  notes TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
)
''';

  static const createContactPhonesSql = '''
CREATE TABLE IF NOT EXISTS contact_phones (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  contact_id INTEGER NOT NULL,
  label TEXT NOT NULL DEFAULT 'mobile',
  phone_number TEXT NOT NULL,
  normalized_number TEXT NOT NULL,
  is_primary INTEGER NOT NULL DEFAULT 0 CHECK (is_primary IN (0, 1)),
  position INTEGER NOT NULL DEFAULT 0,
  FOREIGN KEY (contact_id) REFERENCES contacts(id) ON DELETE CASCADE
)
''';

  static const createContactIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_contacts_display_name
ON contacts(display_name)
''';

  /// Legacy v0.3.1 `trust_level` column clause. It is kept public so the
  /// in-place schema rewrite and the upgrade tests can recognize databases
  /// that still carry the six-state CHECK constraint without ever dropping
  /// or recreating the `entities` table.
  static const legacyEntitiesTrustClause =
      "DEFAULT 'normal' CHECK (trust_level IN ('trusted', 'normal', 'needs_review', 'suspicious', 'blocked', 'fraud'))";

  /// Sprint 1 eight-state trust scale. Existing rows are remapped in place
  /// (`normal` → `unknown`, `needs_review` → `needs_follow_up`,
  /// `fraud` → `potential_fraud`) so no contact is misclassified.
  static const sprint1EntitiesTrustClause =
      "DEFAULT 'unknown' CHECK (trust_level IN ('very_trusted', 'trusted', 'needs_follow_up', 'unknown', 'suspicious', 'spam', 'blocked', 'potential_fraud'))";

  static const createEntitiesSql = '''
CREATE TABLE IF NOT EXISTS entities (
  id TEXT PRIMARY KEY,
  entity_type TEXT NOT NULL CHECK (entity_type IN ('person', 'organization', 'place', 'project', 'other')),
  display_name TEXT NOT NULL,
  search_normalized TEXT NOT NULL,
  trust_level TEXT NOT NULL $sprint1EntitiesTrustClause,
  is_archived INTEGER NOT NULL DEFAULT 0 CHECK (is_archived IN (0, 1)),
  notes TEXT NOT NULL DEFAULT '',
  created_at_utc TEXT NOT NULL,
  updated_at_utc TEXT NOT NULL,
  deleted_at_utc TEXT,
  revision INTEGER NOT NULL DEFAULT 1 CHECK (revision > 0),
  sync_status TEXT NOT NULL DEFAULT 'local' CHECK (sync_status IN ('local', 'pending', 'synced', 'conflict', 'failed')),
  last_synced_at_utc TEXT,
  sync_revision INTEGER NOT NULL DEFAULT 0 CHECK (sync_revision >= 0)
)
''';

  static const createPersonProfilesSql = '''
CREATE TABLE IF NOT EXISTS person_profiles (
  entity_id TEXT PRIMARY KEY,
  given_name TEXT NOT NULL DEFAULT '',
  family_name TEXT NOT NULL DEFAULT '',
  nickname TEXT NOT NULL DEFAULT '',
  full_name TEXT NOT NULL DEFAULT '',
  middle_name TEXT NOT NULL DEFAULT '',
  short_name TEXT NOT NULL DEFAULT '',
  english_name TEXT NOT NULL DEFAULT '',
  avatar_path TEXT NOT NULL DEFAULT '',
  gender TEXT,
  birth_date TEXT,
  region TEXT NOT NULL DEFAULT '',
  country TEXT NOT NULL DEFAULT '',
  address TEXT NOT NULL DEFAULT '',
  email TEXT NOT NULL DEFAULT '',
  website TEXT NOT NULL DEFAULT '',
  first_met_at TEXT,
  source TEXT NOT NULL DEFAULT '',
  organization_name TEXT NOT NULL DEFAULT '',
  job_title TEXT NOT NULL DEFAULT '',
  city TEXT NOT NULL DEFAULT '',
  known_since_utc TEXT,
  met_at TEXT,
  deleted_at_utc TEXT,
  revision INTEGER NOT NULL DEFAULT 1 CHECK (revision > 0),
  sync_status TEXT NOT NULL DEFAULT 'local' CHECK (sync_status IN ('local', 'pending', 'synced', 'conflict', 'failed')),
  last_synced_at_utc TEXT,
  sync_revision INTEGER NOT NULL DEFAULT 0 CHECK (sync_revision >= 0),
  FOREIGN KEY (entity_id) REFERENCES entities(id) ON DELETE CASCADE
)
''';

  /// Sprint 1 columns added to `person_profiles` on already-shipped v0.3.1
  /// databases. Every addition is a constant-default `ALTER TABLE ADD COLUMN`
  /// guarded by `PRAGMA table_info`, so existing rows keep their values and
  /// no table is ever recreated.
  static const personProfileSprint1Columns = <String, String>{
    'full_name': "TEXT NOT NULL DEFAULT ''",
    'middle_name': "TEXT NOT NULL DEFAULT ''",
    'short_name': "TEXT NOT NULL DEFAULT ''",
    'english_name': "TEXT NOT NULL DEFAULT ''",
    'avatar_path': "TEXT NOT NULL DEFAULT ''",
    'gender': 'TEXT',
    'birth_date': 'TEXT',
    'region': "TEXT NOT NULL DEFAULT ''",
    'country': "TEXT NOT NULL DEFAULT ''",
    'address': "TEXT NOT NULL DEFAULT ''",
    'email': "TEXT NOT NULL DEFAULT ''",
    'website': "TEXT NOT NULL DEFAULT ''",
    'first_met_at': 'TEXT',
    'source': "TEXT NOT NULL DEFAULT ''",
  };

  static const createEntityPhonesSql = '''
CREATE TABLE IF NOT EXISTS entity_phones (
  id TEXT PRIMARY KEY,
  entity_id TEXT NOT NULL,
  label TEXT NOT NULL DEFAULT 'mobile',
  raw_number TEXT NOT NULL,
  normalized_e164 TEXT NOT NULL,
  country_code TEXT NOT NULL DEFAULT '',
  phone_type TEXT NOT NULL DEFAULT 'unknown' CHECK (phone_type IN ('personal', 'work', 'home', 'whatsapp', 'secondary', 'emergency', 'fax', 'unknown')),
  carrier TEXT NOT NULL DEFAULT '',
  is_primary INTEGER NOT NULL DEFAULT 0 CHECK (is_primary IN (0, 1)),
  is_preferred INTEGER NOT NULL DEFAULT 0 CHECK (is_preferred IN (0, 1)),
  is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'inactive', 'archived')),
  position INTEGER NOT NULL DEFAULT 0,
  added_at TEXT,
  last_verified_at TEXT,
  notes TEXT NOT NULL DEFAULT '',
  source TEXT NOT NULL DEFAULT '',
  created_at_utc TEXT NOT NULL,
  updated_at_utc TEXT NOT NULL,
  deleted_at_utc TEXT,
  revision INTEGER NOT NULL DEFAULT 1 CHECK (revision > 0),
  sync_status TEXT NOT NULL DEFAULT 'local' CHECK (sync_status IN ('local', 'pending', 'synced', 'conflict', 'failed')),
  last_synced_at_utc TEXT,
  sync_revision INTEGER NOT NULL DEFAULT 0 CHECK (sync_revision >= 0),
  FOREIGN KEY (entity_id) REFERENCES entities(id) ON DELETE CASCADE
)
''';

  /// Sprint 1 rich phone metadata added to the existing `entity_phones` child
  /// table on shipped v0.3.1 databases via guarded `ALTER TABLE ADD COLUMN`.
  /// `raw_number` and the canonical E.164 key (`normalized_e164`) already
  /// existed, so only the missing columns are introduced here.
  static const entityPhoneSprint1Columns = <String, String>{
    'country_code': "TEXT NOT NULL DEFAULT ''",
    'phone_type':
        "TEXT NOT NULL DEFAULT 'unknown' CHECK (phone_type IN ('personal', 'work', 'home', 'whatsapp', 'secondary', 'emergency', 'fax', 'unknown'))",
    'carrier': "TEXT NOT NULL DEFAULT ''",
    'is_preferred': 'INTEGER NOT NULL DEFAULT 0 CHECK (is_preferred IN (0, 1))',
    'status':
        "TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'inactive', 'archived'))",
    'added_at': 'TEXT',
    'last_verified_at': 'TEXT',
    'notes': "TEXT NOT NULL DEFAULT ''",
    'source': "TEXT NOT NULL DEFAULT ''",
  };

  static const createPhoneOwnershipHistorySql = '''
CREATE TABLE IF NOT EXISTS phone_ownership_history (
  id TEXT PRIMARY KEY,
  normalized_e164 TEXT NOT NULL,
  entity_id TEXT NOT NULL,
  previous_display_name TEXT NOT NULL,
  new_display_name TEXT NOT NULL,
  change_type TEXT NOT NULL CHECK (change_type IN ('rename', 'ownership_transfer')),
  changed_at_utc TEXT NOT NULL,
  occurred_at_utc TEXT NOT NULL,
  recorded_at_utc TEXT NOT NULL,
  reason TEXT NOT NULL DEFAULT '',
  sync_status TEXT NOT NULL DEFAULT 'local' CHECK (sync_status IN ('local', 'pending', 'synced', 'conflict', 'failed')),
  FOREIGN KEY (entity_id) REFERENCES entities(id) ON DELETE CASCADE
)
''';

  /// Sprint 1 — previous and alternative names for a contact.
  ///
  /// Deliberately has no foreign key to `entities`: the import rollback path
  /// deletes and re-inserts entity rows in place, and profile data that an
  /// import never modified must survive that restore untouched.
  static const createContactAliasesSql = '''
CREATE TABLE IF NOT EXISTS contact_aliases (
  id TEXT PRIMARY KEY,
  entity_id TEXT NOT NULL,
  alias_type TEXT NOT NULL CHECK (alias_type IN ('previous', 'alternative')),
  alias_value TEXT NOT NULL,
  recorded_at TEXT NOT NULL,
  note TEXT NOT NULL DEFAULT ''
)
''';

  static const createContactAliasesIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_contact_aliases_entity
ON contact_aliases(entity_id, recorded_at DESC)
''';

  static const createContactMergeHistorySql = '''
CREATE TABLE IF NOT EXISTS contact_merge_history (
  merge_id TEXT PRIMARY KEY,
  survivor_entity_id TEXT NOT NULL,
  absorbed_entity_id TEXT NOT NULL,
  merged_at_utc TEXT NOT NULL,
  survivor_post_merge_revision INTEGER NOT NULL,
  absorbed_post_merge_revision INTEGER NOT NULL,
  snapshot_json TEXT NOT NULL,
  undone_at_utc TEXT,
  restore_summary_json TEXT NOT NULL DEFAULT ''
)
''';

  static const createContactMergeHistoryIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_contact_merge_history_entities
ON contact_merge_history(survivor_entity_id, absorbed_entity_id, undone_at_utc)
''';

  /// Sprint 1 — historical ownership of a phone number across contacts.
  ///
  /// Keyed by the normalized number so a multi-year chain
  /// (2020 → 2023 → 2024) is preserved per number instead of being
  /// overwritten. No foreign keys: the history must outlive any entity.
  static const createPhoneIdentityHistorySql = '''
CREATE TABLE IF NOT EXISTS phone_identity_history (
  id TEXT PRIMARY KEY,
  normalized_number TEXT NOT NULL,
  previous_entity_id TEXT,
  previous_owner_name TEXT NOT NULL DEFAULT '',
  current_entity_id TEXT,
  current_owner_name TEXT NOT NULL DEFAULT '',
  changed_at TEXT NOT NULL,
  reason TEXT NOT NULL DEFAULT '',
  source TEXT NOT NULL DEFAULT 'app',
  notes TEXT NOT NULL DEFAULT ''
)
''';

  static const createPhoneIdentityHistoryPhoneIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_phone_identity_history_number
ON phone_identity_history(normalized_number, changed_at DESC)
''';

  static const createPhoneIdentityHistoryEntityIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_phone_identity_history_entity
ON phone_identity_history(current_entity_id, changed_at DESC)
''';

  /// Sprint 1 — immutable audit trail for trust level transitions.
  ///
  /// No foreign key so an import rollback that rebuilds the parent entity row
  /// cannot cascade the audit history away; append-only triggers keep rows
  /// immutable with the same rollback escape hatch used by `timeline_events`.
  static const createContactTrustHistorySql = '''
CREATE TABLE IF NOT EXISTS contact_trust_history (
  id TEXT PRIMARY KEY,
  entity_id TEXT NOT NULL,
  old_level TEXT,
  new_level TEXT NOT NULL,
  changed_at TEXT NOT NULL,
  reason TEXT NOT NULL DEFAULT '',
  note TEXT NOT NULL DEFAULT '',
  changed_by TEXT NOT NULL DEFAULT 'user'
)
''';

  static const createContactTrustHistoryEntityIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_contact_trust_history_entity
ON contact_trust_history(entity_id, changed_at DESC)
''';

  static const createClassificationHistorySql = '''
CREATE TABLE IF NOT EXISTS classification_history (
  id TEXT PRIMARY KEY,
  entity_id TEXT NOT NULL,
  category_id TEXT,
  category_name_snapshot TEXT NOT NULL,
  action TEXT NOT NULL CHECK (action IN ('assigned', 'removed', 'moved_in', 'moved_out', 'rule_accepted', 'category_deleted')),
  source TEXT NOT NULL CHECK (source IN ('manual', 'bulk', 'rule_suggestion', 'import', 'system')),
  rule_id TEXT,
  note TEXT NOT NULL DEFAULT '',
  changed_at_utc TEXT NOT NULL
)
''';

  static const createClassificationHistoryEntityIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_classification_history_entity
ON classification_history(entity_id, changed_at_utc DESC)
''';

  static const createClassificationHistoryAppendOnlyUpdateSql = '''
CREATE TRIGGER IF NOT EXISTS prevent_classification_history_update
BEFORE UPDATE ON classification_history
WHEN COALESCE((SELECT value FROM app_settings WHERE key = 'allow_append_only_rollback'), '0') <> '1'
BEGIN
  SELECT RAISE(ABORT, 'classification_history is append-only');
END
''';

  static const createClassificationHistoryAppendOnlyDeleteSql = '''
CREATE TRIGGER IF NOT EXISTS prevent_classification_history_delete
BEFORE DELETE ON classification_history
WHEN COALESCE((SELECT value FROM app_settings WHERE key = 'allow_append_only_rollback'), '0') <> '1'
BEGIN
  SELECT RAISE(ABORT, 'classification_history is append-only');
END
''';

  static const createTagsSql = '''
CREATE TABLE IF NOT EXISTS tags (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL UNIQUE,
  slug TEXT NOT NULL UNIQUE,
  color_hex TEXT NOT NULL DEFAULT '#0D7A6F',
  icon_key TEXT NOT NULL DEFAULT 'label',
  is_system INTEGER NOT NULL DEFAULT 0 CHECK (is_system IN (0, 1)),
  created_at_utc TEXT NOT NULL,
  sync_status TEXT NOT NULL DEFAULT 'local' CHECK (sync_status IN ('local', 'pending', 'synced', 'conflict', 'failed')),
  last_synced_at_utc TEXT,
  sync_revision INTEGER NOT NULL DEFAULT 0 CHECK (sync_revision >= 0)
)
''';

  static const createEntityTagsSql = '''
CREATE TABLE IF NOT EXISTS entity_tags (
  entity_id TEXT NOT NULL,
  tag_id TEXT NOT NULL,
  PRIMARY KEY (entity_id, tag_id),
  FOREIGN KEY (entity_id) REFERENCES entities(id) ON DELETE CASCADE,
  FOREIGN KEY (tag_id) REFERENCES tags(id) ON DELETE CASCADE
)
''';

  static const createLifeDomainsSql = '''
CREATE TABLE IF NOT EXISTS life_domains (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL UNIQUE,
  slug TEXT NOT NULL UNIQUE,
  icon_key TEXT NOT NULL DEFAULT 'category',
  is_system INTEGER NOT NULL DEFAULT 0 CHECK (is_system IN (0, 1)),
  created_at_utc TEXT NOT NULL,
  sync_status TEXT NOT NULL DEFAULT 'local' CHECK (sync_status IN ('local', 'pending', 'synced', 'conflict', 'failed')),
  last_synced_at_utc TEXT,
  sync_revision INTEGER NOT NULL DEFAULT 0 CHECK (sync_revision >= 0)
)
''';

  static const createEntityLifeDomainsSql = '''
CREATE TABLE IF NOT EXISTS entity_life_domains (
  entity_id TEXT NOT NULL,
  life_domain_id TEXT NOT NULL,
  PRIMARY KEY (entity_id, life_domain_id),
  FOREIGN KEY (entity_id) REFERENCES entities(id) ON DELETE CASCADE,
  FOREIGN KEY (life_domain_id) REFERENCES life_domains(id) ON DELETE CASCADE
)
''';

  static const createTimelineEventsSql = '''
CREATE TABLE IF NOT EXISTS timeline_events (
  id TEXT PRIMARY KEY,
  entity_id TEXT NOT NULL,
  event_type TEXT NOT NULL,
  title TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  occurred_at_utc TEXT NOT NULL,
  recorded_at_utc TEXT NOT NULL,
  source TEXT NOT NULL,
  related_entity_id TEXT,
  is_verified INTEGER NOT NULL DEFAULT 0 CHECK (is_verified IN (0, 1)),
  revision INTEGER NOT NULL DEFAULT 1 CHECK (revision > 0),
  sync_status TEXT NOT NULL DEFAULT 'local' CHECK (sync_status IN ('local', 'pending', 'synced', 'conflict', 'failed')),
  last_synced_at_utc TEXT,
  sync_revision INTEGER NOT NULL DEFAULT 0 CHECK (sync_revision >= 0),
  FOREIGN KEY (entity_id) REFERENCES entities(id) ON DELETE CASCADE,
  FOREIGN KEY (related_entity_id) REFERENCES entities(id) ON DELETE SET NULL
)
''';

  /// Sprint 3 import journal. These tables are deliberately independent from
  /// the parsing layer so an interrupted import can be resumed or rolled back
  /// without retaining source files or network state.
  static const createImportJobsSql = '''
CREATE TABLE IF NOT EXISTS import_jobs (
  id TEXT PRIMARY KEY,
  source_type TEXT NOT NULL CHECK (source_type IN ('device_contacts', 'vcf', 'csv', 'xlsx')),
  source_label TEXT NOT NULL,
  status TEXT NOT NULL CHECK (status IN ('preview', 'committed', 'rolled_back', 'failed')),
  rollback_state TEXT NOT NULL DEFAULT 'idle' CHECK (rollback_state IN ('idle', 'rolling_back', 'completed')),
  total_rows INTEGER NOT NULL DEFAULT 0 CHECK (total_rows >= 0),
  inserted_count INTEGER NOT NULL DEFAULT 0 CHECK (inserted_count >= 0),
  merged_count INTEGER NOT NULL DEFAULT 0 CHECK (merged_count >= 0),
  skipped_count INTEGER NOT NULL DEFAULT 0 CHECK (skipped_count >= 0),
  overwritten_count INTEGER NOT NULL DEFAULT 0,
  duplicate_skipped_count INTEGER NOT NULL DEFAULT 0,
  flagged_count INTEGER NOT NULL DEFAULT 0,
  created_at_utc TEXT NOT NULL,
  committed_at_utc TEXT,
  rolled_back_at_utc TEXT
)
''';

  static const createImportJobItemsSql = '''
CREATE TABLE IF NOT EXISTS import_job_items (
  id TEXT PRIMARY KEY,
  job_id TEXT NOT NULL,
  action TEXT NOT NULL CHECK (action IN ('inserted', 'merged', 'skipped')),
  entity_id TEXT,
  source_row_hash TEXT,
  incoming_name TEXT,
  snapshot_before_json TEXT,
  rollback_state TEXT NOT NULL DEFAULT 'pending' CHECK (rollback_state IN ('pending', 'processed')),
  rollback_processed_at_utc TEXT,
  created_at_utc TEXT NOT NULL,
  FOREIGN KEY (job_id) REFERENCES import_jobs(id) ON DELETE CASCADE,
  FOREIGN KEY (entity_id) REFERENCES entities(id) ON DELETE SET NULL
)
''';

  static const createDuplicateCandidatesSql = '''
CREATE TABLE IF NOT EXISTS duplicate_candidates (
  id TEXT PRIMARY KEY,
  job_id TEXT,
  entity_a_id TEXT,
  entity_b_id TEXT,
  matched_candidate_id TEXT,
  match_scope TEXT NOT NULL DEFAULT 'database' CHECK (match_scope IN ('database', 'intra_file')),
  source_candidate_id TEXT,
  source_row_json TEXT,
  match_reason TEXT NOT NULL CHECK (match_reason IN ('exact_e164', 'exact_normalized_name', 'similar_name')),
  confidence_score REAL NOT NULL CHECK (confidence_score >= 0 AND confidence_score <= 1),
  status TEXT NOT NULL CHECK (status IN ('pending', 'merged', 'dismissed')),
  created_at_utc TEXT NOT NULL,
  resolved_at_utc TEXT,
  FOREIGN KEY (job_id) REFERENCES import_jobs(id) ON DELETE SET NULL,
  FOREIGN KEY (entity_a_id) REFERENCES entities(id) ON DELETE CASCADE,
  FOREIGN KEY (entity_b_id) REFERENCES entities(id) ON DELETE CASCADE
)
''';

  static const createImportJobsCreatedIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_import_jobs_created
ON import_jobs(created_at_utc DESC)
''';

  static const createImportJobItemsJobIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_import_job_items_job
ON import_job_items(job_id, created_at_utc)
''';

  static const createImportJobItemsRollbackIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_import_job_items_rollback
ON import_job_items(job_id, rollback_state, created_at_utc)
''';

  static const createDuplicateCandidatesStatusIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_duplicate_candidates_status
ON duplicate_candidates(status, created_at_utc DESC)
''';

  static const createDuplicateCandidatesJobIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_duplicate_candidates_job
ON duplicate_candidates(job_id, status)
''';

  /// Persisted review queue for numbers flagged by VCF, CSV, XLSX, and
  /// device-contact imports. The table is idempotently ensured on open, so a
  /// v4 SQLCipher database receives it without rebuilding user data.
  static const createNumberTriageItemsSql = '''
CREATE TABLE IF NOT EXISTS number_triage_items (
  id TEXT PRIMARY KEY,
  job_id TEXT,
  source_type TEXT NOT NULL,
  source_label TEXT NOT NULL,
  source_candidate_id TEXT NOT NULL,
  display_name TEXT NOT NULL DEFAULT '',
  raw_number TEXT NOT NULL DEFAULT '',
  normalized_e164 TEXT NOT NULL DEFAULT '',
  issue_type TEXT NOT NULL CHECK (issue_type IN ('incomplete_phone', 'no_phone', 'service_code', 'ambiguous_duplicate')),
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'promoted', 'deleted')),
  entity_id TEXT,
  source_row_json TEXT,
  created_at_utc TEXT NOT NULL,
  resolved_at_utc TEXT,
  FOREIGN KEY (job_id) REFERENCES import_jobs(id) ON DELETE SET NULL,
  FOREIGN KEY (entity_id) REFERENCES entities(id) ON DELETE SET NULL
)
''';

  static const createNumberTriageItemsIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_number_triage_items_queue
ON number_triage_items(status, issue_type, created_at_utc DESC)
''';

  static const createAppSettingsSql = '''
CREATE TABLE IF NOT EXISTS app_settings (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL,
  updated_at_utc TEXT NOT NULL
)
''';

  static const createEntitiesDisplayIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_entities_display_name
ON entities(display_name COLLATE NOCASE)
''';

  static const createEntitiesUpdatedIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_entities_updated_at
ON entities(updated_at_utc DESC)
''';

  static const createEntitiesFilterIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_entities_filter
ON entities(is_archived, trust_level, entity_type)
''';

  static const createEntityPhonesLookupIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_entity_phones_lookup
ON entity_phones(normalized_e164, is_active)
''';

  static const createEntityPhonesEntityIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_entity_phones_entity
ON entity_phones(entity_id, position)
''';

  static const createOwnershipHistoryPhoneIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_phone_ownership_history_phone
ON phone_ownership_history(normalized_e164, changed_at_utc DESC)
''';

  static const createTimelineEntityIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_timeline_events_entity
ON timeline_events(entity_id, occurred_at_utc DESC)
''';

  static const createTimelineTimeIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_timeline_events_time
ON timeline_events(occurred_at_utc DESC)
''';

  static const createEntityTagsTagIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_entity_tags_tag
ON entity_tags(tag_id, entity_id)
''';

  static const createEntityDomainsDomainIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_entity_life_domains_domain
ON entity_life_domains(life_domain_id, entity_id)
''';

  static const createEntitiesSyncIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_entities_sync
ON entities(sync_status, last_synced_at_utc)
''';

  static const createOwnershipHistoryTimeIndexSql = '''
CREATE INDEX IF NOT EXISTS idx_phone_ownership_history_time
ON phone_ownership_history(occurred_at_utc DESC, recorded_at_utc DESC)
''';

  static const createPhoneOwnershipHistoryAppendOnlyTriggerSql = '''
CREATE TRIGGER IF NOT EXISTS prevent_phone_ownership_history_mutation
BEFORE UPDATE ON phone_ownership_history
WHEN COALESCE((SELECT value FROM app_settings WHERE key = 'allow_append_only_rollback'), '0') <> '1'
BEGIN
  SELECT RAISE(ABORT, 'phone_ownership_history is append-only');
END
''';

  static const createPhoneOwnershipHistoryAppendOnlyDeleteTriggerSql = '''
CREATE TRIGGER IF NOT EXISTS prevent_phone_ownership_history_delete
BEFORE DELETE ON phone_ownership_history
WHEN COALESCE((SELECT value FROM app_settings WHERE key = 'allow_append_only_rollback'), '0') <> '1'
BEGIN
  SELECT RAISE(ABORT, 'phone_ownership_history is append-only');
END
''';

  static const createTimelineAppendOnlyTriggerSql = '''
CREATE TRIGGER IF NOT EXISTS prevent_timeline_events_mutation
BEFORE UPDATE ON timeline_events
WHEN COALESCE((SELECT value FROM app_settings WHERE key = 'allow_append_only_rollback'), '0') <> '1'
BEGIN
  SELECT RAISE(ABORT, 'timeline_events is append-only');
END
''';

  static const createTimelineAppendOnlyDeleteTriggerSql = '''
CREATE TRIGGER IF NOT EXISTS prevent_timeline_events_delete
BEFORE DELETE ON timeline_events
WHEN COALESCE((SELECT value FROM app_settings WHERE key = 'allow_append_only_rollback'), '0') <> '1'
BEGIN
  SELECT RAISE(ABORT, 'timeline_events is append-only');
END
''';

  static const createPhoneIdentityHistoryAppendOnlyTriggerSql = '''
CREATE TRIGGER IF NOT EXISTS prevent_phone_identity_history_mutation
BEFORE UPDATE ON phone_identity_history
WHEN COALESCE((SELECT value FROM app_settings WHERE key = 'allow_append_only_rollback'), '0') <> '1'
BEGIN
  SELECT RAISE(ABORT, 'phone_identity_history is append-only');
END
''';

  static const createPhoneIdentityHistoryAppendOnlyDeleteTriggerSql = '''
CREATE TRIGGER IF NOT EXISTS prevent_phone_identity_history_delete
BEFORE DELETE ON phone_identity_history
WHEN COALESCE((SELECT value FROM app_settings WHERE key = 'allow_append_only_rollback'), '0') <> '1'
BEGIN
  SELECT RAISE(ABORT, 'phone_identity_history is append-only');
END
''';

  static const createContactTrustHistoryAppendOnlyTriggerSql = '''
CREATE TRIGGER IF NOT EXISTS prevent_contact_trust_history_mutation
BEFORE UPDATE ON contact_trust_history
WHEN COALESCE((SELECT value FROM app_settings WHERE key = 'allow_append_only_rollback'), '0') <> '1'
BEGIN
  SELECT RAISE(ABORT, 'contact_trust_history is append-only');
END
''';

  static const createContactTrustHistoryAppendOnlyDeleteTriggerSql = '''
CREATE TRIGGER IF NOT EXISTS prevent_contact_trust_history_delete
BEFORE DELETE ON contact_trust_history
WHEN COALESCE((SELECT value FROM app_settings WHERE key = 'allow_append_only_rollback'), '0') <> '1'
BEGIN
  SELECT RAISE(ABORT, 'contact_trust_history is append-only');
END
''';

  const DatabaseSchema._();

  static Future<void> create(Database database, int version) async {
    await database.execute(createSystemProbeSql);
    await createHybridSchema(database, seedLegacyTags: false);
    await createImportSchema(database);
    await createWorkflowSchema(database);
    await ensureContactIntelligenceSchema(database);
    await ensureSoftMergeSchema(database);
  }

  static Future<void> createLegacyV1(Database database) async {
    await database.execute(createSystemProbeSql);
    await database.execute(createContactsSql);
    await database.execute(createContactPhonesSql);
    await database.execute(createContactIndexSql);
  }

  static Future<void> createHybridSchema(dynamic database, {bool seedLegacyTags = true}) async {
    for (final sql in <String>[
      createEntitiesSql,
      createPersonProfilesSql,
      createEntityPhonesSql,
      createPhoneOwnershipHistorySql,
      createTagsSql,
      createEntityTagsSql,
      createLifeDomainsSql,
      createEntityLifeDomainsSql,
      createTimelineEventsSql,
      createAppSettingsSql,
      createEntitiesDisplayIndexSql,
      createEntitiesUpdatedIndexSql,
      createEntitiesFilterIndexSql,
      createEntityPhonesLookupIndexSql,
      createEntityPhonesEntityIndexSql,
      createOwnershipHistoryPhoneIndexSql,
      createTimelineEntityIndexSql,
      createTimelineTimeIndexSql,
      createEntityTagsTagIndexSql,
      createEntityDomainsDomainIndexSql,
      createEntitiesSyncIndexSql,
      createOwnershipHistoryTimeIndexSql,
      createPhoneOwnershipHistoryAppendOnlyTriggerSql,
      createPhoneOwnershipHistoryAppendOnlyDeleteTriggerSql,
      createTimelineAppendOnlyTriggerSql,
      createTimelineAppendOnlyDeleteTriggerSql,
    ]) {
      await database.execute(sql);
    }
    await ensureSprint3AColumns(database);
    await seedTaxonomy(database, seedLegacyTags: seedLegacyTags);
    await database.insert(
      'app_settings',
      <String, Object?>{
        'key': 'default_country_code',
        'value': '+967',
        'updated_at_utc': _nowUtc(),
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    await ensureSearchSchema(database);
  }

  static Future<void> createImportSchema(dynamic database) async {
    // Recreate the append-only guards so a v2 database receives the same
    // narrowly-scoped rollback escape hatch as a fresh v3 database.
    for (final trigger in <String>[
      'prevent_phone_ownership_history_mutation',
      'prevent_phone_ownership_history_delete',
      'prevent_timeline_events_mutation',
      'prevent_timeline_events_delete',
    ]) {
      await database.execute('DROP TRIGGER IF EXISTS $trigger');
    }
    for (final sql in <String>[
      createPhoneOwnershipHistoryAppendOnlyTriggerSql,
      createPhoneOwnershipHistoryAppendOnlyDeleteTriggerSql,
      createTimelineAppendOnlyTriggerSql,
      createTimelineAppendOnlyDeleteTriggerSql,
      createImportJobsSql,
      createImportJobItemsSql,
      createDuplicateCandidatesSql,
      createImportJobsCreatedIndexSql,
      createImportJobItemsJobIndexSql,
      createDuplicateCandidatesStatusIndexSql,
      createDuplicateCandidatesJobIndexSql,
    ]) {
      await database.execute(sql);
    }
    await _ensureImportRollbackColumns(database);
    await _ensureDuplicateCandidateSchema(database);
    await createWorkflowSchema(database);
  }

  /// Idempotent repair for databases that already have the Sprint 3 tables.
  /// It keeps the physical SQLite version at 4 while allowing a later app
  /// build to record duplicates whose counterpart is another row in the same
  /// import file rather than a pre-existing entity.
  static Future<void> ensureImportSchema(dynamic database) async {
    if (!await _hasTable(database, 'import_jobs') ||
        !await _hasTable(database, 'duplicate_candidates')) {
      await createImportSchema(database);
      return;
    }
    await _ensureImportRollbackColumns(database);
    await _ensureDuplicateCandidateSchema(database);
    await ensureWorkflowSchema(database);
  }

  /// Creates the v0.3.1 workflow tables. Both statements are idempotent, so
  /// this is safe on a fresh database, an upgraded v2 database, and an
  /// already-opened v4 database.
  static Future<void> createWorkflowSchema(dynamic database) async {
    for (final sql in <String>[
      createNumberTriageItemsSql,
      createNumberTriageItemsIndexSql,
    ]) {
      await database.execute(sql);
    }
    final columns = (await database.rawQuery('PRAGMA table_info(number_triage_items)') as List)
        .cast<Map<String, Object?>>();
    if (!columns.any((column) => column['name'] == 'service_choice')) {
      await database.execute("ALTER TABLE number_triage_items ADD COLUMN service_choice TEXT NOT NULL DEFAULT ''");
    }
  }

  static Future<void> ensureWorkflowSchema(dynamic database) async {
    await createWorkflowSchema(database);
  }

  /// Sprint 3A additive category metadata and append-only audit schema.
  static Future<void> ensureSprint3AColumns(dynamic database) async {
    final columns = (await database.rawQuery('PRAGMA table_info(tags)') as List)
        .cast<Map<String, Object?>>();
    final names = columns.map((column) => column['name'] as String? ?? '').toSet();
    // Older physical databases may not have the identity schema's tags table
    // yet. The hybrid-schema migration creates it later in the same upgrade.
    if (names.isNotEmpty && !names.contains('sort_order')) {
      await database.execute(
        'ALTER TABLE tags ADD COLUMN sort_order INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (names.isNotEmpty && !names.contains('updated_at_utc')) {
      await database.execute('ALTER TABLE tags ADD COLUMN updated_at_utc TEXT');
    }
    // Recreate these triggers so databases opened after the Sprint 3A release
    // receive the same guarded rollback contract as phone/trust history.
    await database.execute('DROP TRIGGER IF EXISTS prevent_classification_history_update');
    await database.execute('DROP TRIGGER IF EXISTS prevent_classification_history_delete');
    for (final sql in <String>[
      createClassificationHistorySql,
      createClassificationHistoryEntityIndexSql,
      createClassificationHistoryAppendOnlyUpdateSql,
      createClassificationHistoryAppendOnlyDeleteSql,
    ]) {
      await database.execute(sql);
    }
  }

  static Future<void> ensureSprint3ARuleSchema(dynamic database) async {
    await database.execute('''
CREATE TABLE IF NOT EXISTS classification_rules (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  target_category_id TEXT NOT NULL,
  is_enabled INTEGER NOT NULL DEFAULT 1 CHECK (is_enabled IN (0, 1)),
  is_system_default INTEGER NOT NULL DEFAULT 0 CHECK (is_system_default IN (0, 1)),
  priority INTEGER NOT NULL DEFAULT 0,
  applies_to TEXT CHECK (applies_to IS NULL OR applies_to IN ('person', 'organization', 'place', 'project', 'other')),
  match_field TEXT NOT NULL CHECK (match_field IN ('display_name', 'organization', 'job_title', 'city', 'email_domain', 'phone_syntax_class', 'phone_prefix', 'notes')),
  match_operator TEXT NOT NULL CHECK (match_operator IN ('contains', 'starts_with', 'equals', 'honorific_match')),
  match_pattern TEXT NOT NULL,
  created_at_utc TEXT NOT NULL,
  updated_at_utc TEXT NOT NULL
)
''');
    await database.execute('''
CREATE TABLE IF NOT EXISTS classification_suggestion_dismissals (
  id TEXT PRIMARY KEY,
  entity_id TEXT NOT NULL,
  rule_id TEXT NOT NULL,
  target_category_id TEXT NOT NULL,
  dismissed_at_utc TEXT NOT NULL,
  UNIQUE(entity_id, rule_id)
)
''');
    await database.execute('''
CREATE INDEX IF NOT EXISTS idx_classification_rules_enabled_priority
ON classification_rules(is_enabled, priority DESC, id)
''');
    await database.execute('''
CREATE INDEX IF NOT EXISTS idx_classification_dismissals_pair
ON classification_suggestion_dismissals(entity_id, rule_id)
''');

    final marker = (await database.query('app_settings', columns: <String>['value'],
      where: 'key = ?', whereArgs: <Object?>['sprint3a_rules_seeded_v1'], limit: 1) as List)
        .cast<Map<String, Object?>>();
    if (marker.isNotEmpty && marker.single['value'] == '1') return;
    final categoryRows = (await database.query('tags', columns: <String>['id', 'slug']) as List)
        .cast<Map<String, Object?>>();
    final idBySlug = <String, String>{
      for (final row in categoryRows) row['slug'] as String: row['id'] as String,
    };
    final now = _nowUtc();
    final rules = <Map<String, Object?>>[];
    void add(String name, String slug, String field, String matchOperator, String pattern, {String? appliesTo}) {
      final categoryId = idBySlug[slug];
      if (categoryId == null) return;
      rules.add(<String, Object?>{
        'id': UuidValue.stable('sprint3a-rule-$slug-$field-$pattern'),
        'name': name,
        'target_category_id': categoryId,
        'is_enabled': 1,
        'is_system_default': 1,
        'priority': 0,
        'applies_to': appliesTo,
        'match_field': field,
        'match_operator': matchOperator,
        'match_pattern': pattern,
        'created_at_utc': now,
        'updated_at_utc': now,
      });
    }
    add('أكواد الخدمة', 'service_numbers', 'phone_syntax_class', 'equals', 'ussdServiceCode');
    for (final word in <String>['شركة', 'مؤسسة', 'متجر', 'صيدلية', 'مكتب']) {
      add('جهة تجارية: $word', 'suppliers', 'display_name', 'contains', word);
    }
    for (final word in <String>['مستشفى', 'عيادة']) {
      add('جهة صحية: $word', 'hospitals', 'display_name', 'contains', word);
    }
    add('جامعة في اسم الجهة', 'universities', 'organization', 'contains', 'جامعة', appliesTo: 'organization');
    for (final word in <String>['أبي', 'أخي', 'عمي', 'خالي']) {
      add('قرابة: $word', 'family', 'display_name', 'contains', word);
    }
    for (final rule in rules) {
      await database.insert('classification_rules', rule, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    await database.insert('app_settings', <String, Object?>{
      'key': 'sprint3a_rules_seeded_v1', 'value': '1', 'updated_at_utc': now,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Additive Sprint 2 soft-merge schema. Call from the database create/upgrade
  /// transaction; existing tables and rows are never rebuilt or removed.
  static Future<void> ensureSoftMergeSchema(dynamic database) async {
    final entityColumns = (await database.rawQuery('PRAGMA table_info(entities)') as List)
        .cast<Map<String, Object?>>();
    final hasMergedInto = entityColumns.any(
      (column) => column['name'] == 'merged_into_entity_id',
    );
    if (!hasMergedInto) {
      await database.execute(
        'ALTER TABLE entities ADD COLUMN merged_into_entity_id TEXT',
      );
    }
    await database.execute('''
CREATE INDEX IF NOT EXISTS idx_entities_merged_into
ON entities(merged_into_entity_id)
''');
    await database.execute(createContactMergeHistorySql);
    await database.execute(createContactMergeHistoryIndexSql);
  }

  /// Sprint 1 contact-intelligence schema (rich profile, multi-phone
  /// metadata, phone identity history, trust audit).
  ///
  /// Every step is idempotent and guarded: the three new tables use
  /// `CREATE TABLE IF NOT EXISTS`, the new `person_profiles` / `entity_phones`
  /// columns are added only after a `PRAGMA table_info` check, and no
  /// existing table is ever dropped or recreated. The caller runs this inside
  /// its transaction so the `trust_level` CHECK rewrite, the schema reload,
  /// and the legacy value remap commit or roll back together — a shipped
  /// v0.3.1 database with thousands of records upgrades in place without
  /// losing a single row.
  static Future<void> ensureContactIntelligenceSchema(dynamic database) async {
    await ensureSprint3AColumns(database);
    await _widenEntitiesTrustCheck(database);
    await _remapLegacyTrustLevels(database);
    for (final sql in <String>[
      createContactAliasesSql,
      createContactAliasesIndexSql,
      createPhoneIdentityHistorySql,
      createPhoneIdentityHistoryPhoneIndexSql,
      createPhoneIdentityHistoryEntityIndexSql,
      createPhoneIdentityHistoryAppendOnlyTriggerSql,
      createPhoneIdentityHistoryAppendOnlyDeleteTriggerSql,
      createContactTrustHistorySql,
      createContactTrustHistoryEntityIndexSql,
      createContactTrustHistoryAppendOnlyTriggerSql,
      createContactTrustHistoryAppendOnlyDeleteTriggerSql,
    ]) {
      await database.execute(sql);
    }
    await _ensureSprint1Columns(
      database,
      'person_profiles',
      personProfileSprint1Columns,
    );
    await _ensureSprint1Columns(
      database,
      'entity_phones',
      entityPhoneSprint1Columns,
    );
    await _backfillSprint1PhoneMetadata(database);
  }

  /// Rewrites only the `trust_level` CHECK clause inside `sqlite_master`.
  ///
  /// SQLite cannot `ALTER` a CHECK constraint, and dropping/recreating
  /// `entities` would destroy shipped rows, so the schema row is updated in
  /// place with `writable_schema`. `writable_schema = RESET` immediately
  /// reloads the schema on the active connection and `integrity_check` runs
  /// inside the same transaction before any remapped value is written; a
  /// failure rolls the whole transaction back, leaving the database exactly
  /// as it was.
  static Future<void> _widenEntitiesTrustCheck(dynamic database) async {
    final rows = (await database.rawQuery(
      "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'entities'",
    ) as List)
        .cast<Map<String, Object?>>();
    if (rows.isEmpty) {
      return;
    }
    final currentSql = rows.first['sql'] as String? ?? '';
    if (!currentSql.contains(legacyEntitiesTrustClause)) {
      return;
    }
    final updatedSql = currentSql.replaceFirst(
      legacyEntitiesTrustClause,
      sprint1EntitiesTrustClause,
    );
    await database.execute('PRAGMA writable_schema = ON');
    await database.rawUpdate(
      "UPDATE sqlite_master SET sql = ? WHERE type = 'table' AND name = 'entities'",
      <Object?>[updatedSql],
    );
    await database.execute('PRAGMA writable_schema = RESET');
    // `PRAGMA integrity_check` re-validates every row against the rewritten
    // CHECK, so the shipped legacy values must be remapped onto the new
    // scale before the verification runs — in the same transaction, so a
    // failed check still rolls the schema rewrite back untouched.
    await _remapLegacyTrustLevels(database);
    final integrity = (await database.rawQuery('PRAGMA integrity_check') as List)
        .cast<Map<String, Object?>>();
    if (integrity.isEmpty || integrity.first.values.first != 'ok') {
      throw StateError(
        'The trust_level CHECK rewrite did not pass PRAGMA integrity_check.',
      );
    }
  }

  /// Maps shipped six-state values onto the Sprint 1 eight-state scale
  /// (`normal` → `unknown`, `needs_review` → `needs_follow_up`,
  /// `fraud` → `potential_fraud`) without touching rows that already use the
  /// new scale. Idempotent: after the first run no legacy value remains.
  static Future<void> _remapLegacyTrustLevels(dynamic database) async {
    await database.execute(
      "UPDATE entities SET trust_level = 'unknown' WHERE trust_level = 'normal'",
    );
    await database.execute(
      "UPDATE entities SET trust_level = 'needs_follow_up' WHERE trust_level = 'needs_review'",
    );
    await database.execute(
      "UPDATE entities SET trust_level = 'potential_fraud' WHERE trust_level = 'fraud'",
    );
  }

  static Future<void> _ensureSprint1Columns(
    dynamic database,
    String table,
    Map<String, String> columns,
  ) async {
    final existing = (await database.rawQuery('PRAGMA table_info($table)') as List)
        .cast<Map<String, Object?>>();
    final names = existing
        .map((column) => column['name'] as String? ?? '')
        .toSet();
    for (final entry in columns.entries) {
      if (!names.contains(entry.key)) {
        await database.execute(
          'ALTER TABLE $table ADD COLUMN ${entry.key} ${entry.value}',
        );
      }
    }
  }

  static Future<void> _backfillSprint1PhoneMetadata(dynamic database) async {
    // Derive the typed classification from the legacy label exactly once,
    // before added_at is populated, so a user-chosen `unknown` is never
    // overwritten on a later open.
    await database.execute('''
UPDATE entity_phones
SET phone_type = CASE label
  WHEN 'mobile' THEN 'personal'
  WHEN 'work' THEN 'work'
  WHEN 'home' THEN 'home'
  WHEN 'whatsapp' THEN 'whatsapp'
  WHEN 'secondary' THEN 'secondary'
  WHEN 'emergency' THEN 'emergency'
  WHEN 'fax' THEN 'fax'
  ELSE 'unknown'
END
WHERE phone_type = 'unknown' AND added_at IS NULL
''');
    await database.execute(
      "UPDATE entity_phones SET added_at = created_at_utc WHERE added_at IS NULL",
    );
    // Rows disabled by the pre-Sprint-1 flows (is_active = 0) become
    // `inactive`; rows archived later keep their status because this only
    // touches rows still carrying the default `active` value.
    await database.execute(
      "UPDATE entity_phones SET status = 'inactive' WHERE is_active = 0 AND status = 'active'",
    );
    await database.execute(
      'UPDATE entity_phones SET is_preferred = 1 WHERE is_primary = 1 AND is_preferred = 0',
    );
  }

  /// Called by sqflite's onUpgrade callback. sqflite invokes this callback
  /// inside its own upgrade transaction, so this method must not open a nested
  /// transaction.
  static Future<void> upgrade(
    Database database,
    int oldVersion,
    int newVersion,
  ) async {
    await _upgradeInTransaction(database, oldVersion, newVersion);
  }

  static Future<void> _upgradeInTransaction(
    dynamic database,
    int oldVersion,
    int newVersion,
  ) async {
    final hasLegacyContacts = await _hasTable(database, 'contacts');
    final hasEntities = await _hasTable(database, 'entities');
    if (hasLegacyContacts && !hasEntities) {
      await _migrateLegacyV1InTransaction(database);
    } else {
      await createHybridSchema(database, seedLegacyTags: false);
    }
    if (oldVersion < importSchemaVersion ||
        !await _hasTable(database, 'import_jobs')) {
      await createImportSchema(database);
    } else {
      await _ensureImportRollbackColumns(database);
      await _ensureDuplicateCandidateSchema(database);
    }
    await createWorkflowSchema(database);
    await ensureContactIntelligenceSchema(database);
    await ensureSoftMergeSchema(database);
  }

  /// Public transaction-wrapped entry point used by migration tests and tools.
  static Future<void> migrateLegacyV1(Database database) async {
    await database.transaction<void>((transaction) async {
      await _migrateLegacyV1InTransaction(transaction);
    });
  }

  /// Explicit v2 -> v3 migration API used by the Sprint 3 proof. The
  /// database's physical user_version remains one step higher because v1 was
  /// already shipped as SQLite version 3 in Sprint 2.
  static Future<void> migrateV2ToV3(Database database) async {
    await database.transaction<void>((transaction) async {
      await _upgradeInTransaction(transaction, hybridSchemaVersion, importSchemaVersion);
    });
  }

  static Future<bool> ensureSearchSchema(dynamic database) async {
    if (await _hasTable(database, 'entities_fts')) {
      return true;
    }
    try {
      await database.execute('''
CREATE VIRTUAL TABLE IF NOT EXISTS entities_fts USING fts5(
  entity_id UNINDEXED,
  display_name,
  nickname,
  organization_name,
  city,
  notes,
  tags
)
''');
      return true;
    } catch (_) {
      await database.execute('''
CREATE TABLE IF NOT EXISTS entities_search_index (
  entity_id TEXT PRIMARY KEY,
  search_text TEXT NOT NULL,
  updated_at_utc TEXT NOT NULL,
  FOREIGN KEY (entity_id) REFERENCES entities(id) ON DELETE CASCADE
)
''');
      await database.execute('''
CREATE INDEX IF NOT EXISTS idx_entities_search_index_text
ON entities_search_index(search_text)
''');
      return false;
    }
  }

  static const sprint3ACategories = <Map<String, Object?>>[
    <String, Object?>{'slug': 'family', 'name': 'العائلة', 'color_hex': '#0D7A6F', 'icon_key': 'family_restroom'},
    <String, Object?>{'slug': 'relatives', 'name': 'الأقارب', 'color_hex': '#15803D', 'icon_key': 'groups'},
    <String, Object?>{'slug': 'in_laws', 'name': 'الأنساب', 'color_hex': '#0F766E', 'icon_key': 'family_restroom'},
    <String, Object?>{'slug': 'friends', 'name': 'الأصدقاء', 'color_hex': '#2563EB', 'icon_key': 'sentiment_satisfied'},
    <String, Object?>{'slug': 'school_peers', 'name': 'زملاء المدرسة', 'color_hex': '#7C3AED', 'icon_key': 'school'},
    <String, Object?>{'slug': 'university_peers', 'name': 'زملاء الجامعة', 'color_hex': '#6D28D9', 'icon_key': 'school'},
    <String, Object?>{'slug': 'grad_peers', 'name': 'زملاء الدراسات العليا', 'color_hex': '#5B21B6', 'icon_key': 'school'},
    <String, Object?>{'slug': 'work_colleagues', 'name': 'زملاء العمل', 'color_hex': '#A16207', 'icon_key': 'work'},
    <String, Object?>{'slug': 'clients', 'name': 'العملاء', 'color_hex': '#C2410C', 'icon_key': 'business_center'},
    <String, Object?>{'slug': 'suppliers', 'name': 'الموردون', 'color_hex': '#475569', 'icon_key': 'inventory_2'},
    <String, Object?>{'slug': 'partners', 'name': 'الشركاء', 'color_hex': '#0369A1', 'icon_key': 'handshake'},
    <String, Object?>{'slug': 'investors', 'name': 'المستثمرون', 'color_hex': '#047857', 'icon_key': 'account_balance'},
    <String, Object?>{'slug': 'government', 'name': 'الجهات الحكومية', 'color_hex': '#334155', 'icon_key': 'account_balance'},
    <String, Object?>{'slug': 'hospitals', 'name': 'المستشفيات', 'color_hex': '#BE123C', 'icon_key': 'local_hospital'},
    <String, Object?>{'slug': 'universities', 'name': 'الجامعات', 'color_hex': '#4338CA', 'icon_key': 'school'},
    <String, Object?>{'slug': 'vip', 'name': 'الشخصيات المهمة', 'color_hex': '#B45309', 'icon_key': 'star'},
    <String, Object?>{'slug': 'neighbors', 'name': 'الجيران', 'color_hex': '#15803D', 'icon_key': 'home'},
    <String, Object?>{'slug': 'acquaintances', 'name': 'المعارف', 'color_hex': '#64748B', 'icon_key': 'people'},
    <String, Object?>{'slug': 'service_numbers', 'name': 'أرقام الخدمات', 'color_hex': '#0E7490', 'icon_key': 'support_agent'},
  ];

  /// Runs the pre-seed backup gate and one-time adoption without nesting the
  /// adoption transaction inside a database open callback.
  static Future<Map<String, int>> prepareAndAdoptSprint3ACategories(
    dynamic database, {
    required Future<void> Function() createBackup,
  }) async {
    final marker = (await database.query(
      'app_settings', columns: <String>['value'], where: 'key = ?',
      whereArgs: <Object?>['sprint3a_categories_seeded_v1'], limit: 1,
    ) as List).cast<Map<String, Object?>>();
    if (marker.isNotEmpty && marker.single['value'] == '1') {
      return const <String, int>{'adopted': 0, 'added': 0};
    }
    final counts = await database.rawQuery('''
SELECT (SELECT COUNT(*) FROM entities) AS entity_count,
       (SELECT COUNT(*) FROM tags) AS tag_count
''');
    final row = counts.single;
    if ((row['entity_count'] as int? ?? 0) > 0 || (row['tag_count'] as int? ?? 0) > 0) {
      await createBackup();
    }
    final result = await database.transaction(
      (dynamic transaction) async => adoptSprint3ACategories(transaction),
    );
    return Map<String, int>.from(result as Map);
  }

  /// One-time, in-place adoption of the Sprint 3A category taxonomy.
  /// Caller is responsible for taking the pre-seed encrypted backup first.
  static Future<Map<String, int>> adoptSprint3ACategories(dynamic database) async {
    final marker = (await database.query(
      'app_settings',
      columns: <String>['value'],
      where: 'key = ?',
      whereArgs: <Object?>['sprint3a_categories_seeded_v1'],
      limit: 1,
    ) as List).cast<Map<String, Object?>>();
    if (marker.isNotEmpty && marker.single['value'] == '1') {
      return const <String, int>{'adopted': 0, 'added': 0};
    }

    var adopted = 0;
    var added = 0;
    final now = _nowUtc();
    final tags = (await database.query('tags') as List).cast<Map<String, Object?>>();
    final usedIds = <String>{};
    final normalizedNameById = <String, String>{
      for (final tag in tags)
        tag['id'] as String: ArabicTextNormalizer.normalizeForComparison(tag['name'] as String? ?? ''),
    };

    for (var index = 0; index < sprint3ACategories.length; index++) {
      final category = sprint3ACategories[index];
      final slug = category['slug'] as String;
      final name = category['name'] as String;
      final normalized = ArabicTextNormalizer.normalizeForComparison(name);
      Map<String, Object?>? match;
      for (final tag in tags) {
        if (!usedIds.contains(tag['id']) && tag['slug'] == slug) {
          match = tag;
          break;
        }
      }
      if (match == null) {
        for (final tag in tags) {
          if (!usedIds.contains(tag['id']) && normalizedNameById[tag['id']] == normalized) {
            match = tag;
            break;
          }
        }
      }
      if (match == null && slug == 'vip') {
        for (final tag in tags) {
          if (!usedIds.contains(tag['id']) &&
              ((tag['name'] as String? ?? '').trim() == 'شخصيات مهمة' || tag['slug'] == 'vip')) {
            match = tag;
            break;
          }
        }
      }

      if (match == null) {
        final id = UuidValue.stable('sprint3a-category-$slug');
        await database.insert('tags', <String, Object?>{
          'id': id,
          'name': name,
          'slug': slug,
          'color_hex': category['color_hex'],
          'icon_key': category['icon_key'],
          'is_system': 1,
          'created_at_utc': now,
          'sort_order': index,
          'updated_at_utc': now,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        final inserted = (await database.query('tags', where: 'slug = ?', whereArgs: <Object?>[slug], limit: 1) as List)
            .cast<Map<String, Object?>>();
        if (inserted.isEmpty) {
          throw StateError('Could not safely create Sprint 3A category metadata.');
        }
        usedIds.add(inserted.single['id'] as String);
        added++;
      } else {
        final id = match['id'] as String;
        usedIds.add(id);
        final collidingSlug = tags.any((candidate) => candidate['id'] != id && candidate['slug'] == slug);
        await database.update('tags', <String, Object?>{
          'is_system': 1,
          'sort_order': index,
          'updated_at_utc': now,
          if (!collidingSlug) 'slug': slug,
        }, where: 'id = ?', whereArgs: <Object?>[id]);
        adopted++;
      }
    }

    for (final entry in <String, int>{
      'sprint3a_adopted_count': adopted,
      'sprint3a_added_count': added,
    }.entries) {
      await database.insert('app_settings', <String, Object?>{
        'key': entry.key,
        'value': '${entry.value}',
        'updated_at_utc': now,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await database.insert('app_settings', <String, Object?>{
      'key': 'sprint3a_adoption_summary_acked',
      'value': '0',
      'updated_at_utc': now,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    await database.insert('app_settings', <String, Object?>{
      'key': 'sprint3a_categories_seeded_v1',
      'value': '1',
      'updated_at_utc': now,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    return <String, int>{'adopted': adopted, 'added': added};
  }

  static Future<bool> hasFts5(dynamic database) async {
    return _hasTable(database, 'entities_fts');
  }

  static Future<void> seedTaxonomy(dynamic database, {bool seedLegacyTags = true}) async {
    final now = _nowUtc();
    final tags = <Map<String, Object?>>[
      <String, Object?>{'slug': 'family', 'name': 'العائلة', 'color_hex': '#0D7A6F', 'icon_key': 'family_restroom'},
      <String, Object?>{'slug': 'relatives', 'name': 'الأقارب', 'color_hex': '#15803D', 'icon_key': 'groups'},
      <String, Object?>{'slug': 'friends', 'name': 'الأصدقاء', 'color_hex': '#2563EB', 'icon_key': 'sentiment_satisfied'},
      <String, Object?>{'slug': 'coworkers', 'name': 'زملاء العمل', 'color_hex': '#A16207', 'icon_key': 'work'},
      <String, Object?>{'slug': 'classmates', 'name': 'زملاء الدراسة', 'color_hex': '#7C3AED', 'icon_key': 'school'},
      <String, Object?>{'slug': 'clients', 'name': 'العملاء', 'color_hex': '#C2410C', 'icon_key': 'business_center'},
      <String, Object?>{'slug': 'suppliers', 'name': 'الموردون', 'color_hex': '#475569', 'icon_key': 'inventory_2'},
      <String, Object?>{'slug': 'important', 'name': 'شخصيات مهمة', 'color_hex': '#B45309', 'icon_key': 'star'},
    ];
    final seededRows = (await database.query(
      'app_settings',
      columns: <String>['value'],
      where: 'key = ?',
      whereArgs: <Object?>['sprint3a_categories_seeded_v1'],
      limit: 1,
    ) as List).cast<Map<String, Object?>>();
    final sprint3aSeeded = seededRows.isNotEmpty && seededRows.single['value'] == '1';
    final rowCounts = await database.rawQuery('''
SELECT (SELECT COUNT(*) FROM entities) AS entity_count,
       (SELECT COUNT(*) FROM tags) AS tag_count
''');
    final hasExistingRecords = (rowCounts.single['entity_count'] as int? ?? 0) > 0 ||
        (rowCounts.single['tag_count'] as int? ?? 0) > 0;
    if (seedLegacyTags && !sprint3aSeeded && !hasExistingRecords) {
    for (final tag in tags) {
      await database.insert(
        'tags',
        <String, Object?>{
          'id': UuidValue.stable('system-tag-${tag['slug']}'),
          ...tag,
          'is_system': 1,
          'created_at_utc': now,
        },
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
    }

    final domains = <Map<String, String>>[
      <String, String>{'slug': 'family', 'name': 'الأسرة', 'icon_key': 'family_restroom'},
      <String, String>{'slug': 'work', 'name': 'العمل', 'icon_key': 'work'},
      <String, String>{'slug': 'education', 'name': 'التعليم', 'icon_key': 'school'},
      <String, String>{'slug': 'health', 'name': 'الصحة', 'icon_key': 'health_and_safety'},
      <String, String>{'slug': 'finance', 'name': 'المال', 'icon_key': 'account_balance'},
      <String, String>{'slug': 'projects', 'name': 'المشاريع', 'icon_key': 'account_tree'},
      <String, String>{'slug': 'travel', 'name': 'السفر', 'icon_key': 'flight_takeoff'},
      <String, String>{'slug': 'hobbies', 'name': 'الهوايات', 'icon_key': 'interests'},
    ];
    for (final domain in domains) {
      await database.insert(
        'life_domains',
        <String, Object?>{
          'id': UuidValue.stable('system-domain-${domain['slug']}'),
          ...domain,
          'is_system': 1,
          'created_at_utc': now,
        },
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
  }

  static Future<void> _migrateLegacyV1InTransaction(dynamic database) async {
    final hasLegacyPhones = await _hasTable(database, 'contact_phones');
    if (hasLegacyPhones) {
      await database.execute('ALTER TABLE contact_phones RENAME TO legacy_contact_phones');
    }
    await database.execute('ALTER TABLE contacts RENAME TO legacy_contacts');
    await database.execute(createSystemProbeSql);
    await createHybridSchema(database, seedLegacyTags: false);

    final legacyContacts = (await database.query('legacy_contacts') as List).cast<Map<String, Object?>>();
    final legacyPhones = hasLegacyPhones
        ? (await database.query('legacy_contact_phones') as List).cast<Map<String, Object?>>()
        : <Map<String, Object?>>[];
    final phonesByContact = <int, List<Map<String, Object?>>>{};
    final legacyTagCache = <String, String>{};
    final legacyTagRows = (await database.query('tags') as List).cast<Map<String, Object?>>();
    final legacyOccupiedSlugs = legacyTagRows.map((tag) => tag['slug'] as String? ?? '').toSet();
    for (final tag in legacyTagRows) {
      final key = ArabicTextNormalizer.normalizeForComparison(tag['name'] as String? ?? '');
      if (key.isNotEmpty) legacyTagCache.putIfAbsent(key, () => tag['id'] as String);
    }
    for (final phone in legacyPhones) {
      final contactId = phone['contact_id'] as int;
      phonesByContact.putIfAbsent(contactId, () => <Map<String, Object?>>[]).add(phone);
    }

    for (final row in legacyContacts) {
      final legacyId = row['id'] as int;
      final entityId = UuidValue.stable('legacy-entity-$legacyId');
      final created = _utcIso(row['created_at']);
      final updated = _utcIso(row['updated_at'] ?? row['created_at']);
      final displayName = (row['display_name'] as String? ?? '').trim();
      final organization = (row['organization'] as String? ?? '').trim();
      final category = (row['category'] as String? ?? '').trim();
      final notes = (row['notes'] as String? ?? '').trim();

      await database.insert(
        'entities',
        <String, Object?>{
          'id': entityId,
          'entity_type': 'person',
          'display_name': displayName,
          'search_normalized': ArabicTextNormalizer.normalize(
            '$displayName ${row['given_name'] ?? ''} ${row['family_name'] ?? ''} $organization $category $notes',
          ),
          'trust_level': 'unknown',
          'is_archived': 0,
          'notes': notes,
          'created_at_utc': created,
          'updated_at_utc': updated,
          'revision': 1,
        },
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
      await database.insert(
        'person_profiles',
        <String, Object?>{
          'entity_id': entityId,
          'given_name': row['given_name'] as String? ?? '',
          'family_name': row['family_name'] as String? ?? '',
          'organization_name': organization,
        },
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );

      if (category.isNotEmpty) {
        final normalizedCategory = ArabicTextNormalizer.normalizeForComparison(category);
        var tagId = legacyTagCache[normalizedCategory];
        if (tagId == null) {
          tagId = UuidValue.stable('legacy-tag-$normalizedCategory');
          final slug = TagSlugger.create(category, legacyOccupiedSlugs);
          legacyOccupiedSlugs.add(slug);
          await database.insert(
            'tags',
            <String, Object?>{
              'id': tagId,
              'name': category,
              'slug': slug,
              'color_hex': '#0D7A6F',
              'icon_key': 'label',
              'is_system': 0,
              'created_at_utc': updated,
              'updated_at_utc': updated,
            },
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
          legacyTagCache[normalizedCategory] = tagId;
        }
        await database.insert(
          'entity_tags',
          <String, Object?>{'entity_id': entityId, 'tag_id': tagId},
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }

      var position = 0;
      for (final phone in phonesByContact[legacyId] ?? const <Map<String, Object?>>[]) {
        final raw = phone['phone_number'] as String? ?? '';
        final normalized = normalizePhoneNumber(raw);
        if (normalized.isEmpty) {
          continue;
        }
        await database.insert(
          'entity_phones',
          <String, Object?>{
            'id': UuidValue.stable('legacy-phone-$legacyId-$position'),
            'entity_id': entityId,
            'label': phone['label'] as String? ?? 'mobile',
            'raw_number': raw,
            'normalized_e164': normalized,
            'is_primary': phone['is_primary'] as int? ?? (position == 0 ? 1 : 0),
            'is_active': 1,
            'position': position,
            'created_at_utc': created,
            'updated_at_utc': updated,
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        position++;
      }

      await database.insert(
        'timeline_events',
        <String, Object?>{
          'id': UuidValue.stable('legacy-event-$legacyId'),
          'entity_id': entityId,
          'event_type': 'legacy_import',
          'title': 'استيراد جهة اتصال سابقة',
          'description': 'تم نقل السجل من بنية جهات الاتصال السابقة دون حذف بياناته.',
          'occurred_at_utc': created,
          'recorded_at_utc': _nowUtc(),
          'source': 'migration_v1_to_v2',
          'is_verified': 1,
        },
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }

    await _refreshAllSearchRows(database);
    await database.execute('DROP TABLE IF EXISTS legacy_contact_phones');
    await database.execute('DROP TABLE IF EXISTS legacy_contacts');
  }

  static Future<void> _refreshAllSearchRows(dynamic database) async {
    final rows = (await database.query('entities') as List).cast<Map<String, Object?>>();
    for (final row in rows) {
      final entityId = row['id'] as String;
      final profile = (await database.query(
        'person_profiles',
        where: 'entity_id = ?',
        whereArgs: <Object?>[entityId],
        limit: 1,
      ) as List).cast<Map<String, Object?>>();
      final tags = (await database.rawQuery(
        '''SELECT tags.name FROM tags INNER JOIN entity_tags ON entity_tags.tag_id = tags.id WHERE entity_tags.entity_id = ?''',
        <Object?>[entityId],
      ) as List).cast<Map<String, Object?>>();
      final profileRow = profile.isEmpty ? const <String, Object?>{} : profile.single;
      final normalizedDisplayName = ArabicTextNormalizer.normalize(row['display_name'] as String? ?? '');
      final normalizedNickname = ArabicTextNormalizer.normalize(profileRow['nickname'] as String? ?? '');
      final normalizedOrganization = ArabicTextNormalizer.normalize(profileRow['organization_name'] as String? ?? '');
      final normalizedCity = ArabicTextNormalizer.normalize(profileRow['city'] as String? ?? '');
      final normalizedNotes = ArabicTextNormalizer.normalize(row['notes'] as String? ?? '');
      final normalizedTags = ArabicTextNormalizer.normalize(tags.map((tag) => tag['name']).join(' '));
      final searchText = '$normalizedDisplayName $normalizedNickname $normalizedOrganization $normalizedCity $normalizedNotes $normalizedTags'.trim();
      if (await hasFts5(database)) {
        await database.delete('entities_fts', where: 'entity_id = ?', whereArgs: <Object?>[entityId]);
        await database.insert('entities_fts', <String, Object?>{
          'entity_id': entityId,
          'display_name': normalizedDisplayName,
          'nickname': normalizedNickname,
          'organization_name': normalizedOrganization,
          'city': normalizedCity,
          'notes': normalizedNotes,
          'tags': normalizedTags,
        });
      } else {
        await database.insert(
          'entities_search_index',
          <String, Object?>{
            'entity_id': entityId,
            'search_text': searchText,
            'updated_at_utc': _nowUtc(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    }
  }

  static Future<void> _ensureImportRollbackColumns(dynamic database) async {
    if (await _hasTable(database, 'import_jobs')) {
      final jobColumns = (await database.rawQuery('PRAGMA table_info(import_jobs)') as List)
          .cast<Map<String, Object?>>();
      final jobNames = jobColumns.map((column) => column['name'] as String? ?? '').toSet();
      if (!jobNames.contains('rollback_state')) {
        // ALTER TABLE ADD COLUMN is safe for the already-shipped v3 table and
        // preserves every preview/commit journal row. The repository controls
        // the allowed values while old databases transition to resumable
        // rollback.
        await database.execute(
          "ALTER TABLE import_jobs ADD COLUMN rollback_state TEXT NOT NULL DEFAULT 'idle'",
        );
      }
      for (final column in <String>[
        'overwritten_count',
        'duplicate_skipped_count',
        'flagged_count',
      ]) {
        if (!jobNames.contains(column)) {
          await database.execute(
            'ALTER TABLE import_jobs ADD COLUMN $column INTEGER NOT NULL DEFAULT 0',
          );
        }
      }
    }
    if (await _hasTable(database, 'import_job_items')) {
      final itemColumns = (await database.rawQuery('PRAGMA table_info(import_job_items)') as List)
          .cast<Map<String, Object?>>();
      final itemNames = itemColumns.map((column) => column['name'] as String? ?? '').toSet();
      for (final column in const ['source_row_hash', 'incoming_name']) {
        if (!itemNames.contains(column)) {
          await database.execute('ALTER TABLE import_job_items ADD COLUMN $column TEXT');
        }
      }
      if (!itemNames.contains('rollback_state')) {
        await database.execute(
          "ALTER TABLE import_job_items ADD COLUMN rollback_state TEXT NOT NULL DEFAULT 'pending'",
        );
      }
      if (!itemNames.contains('rollback_processed_at_utc')) {
        await database.execute(
          'ALTER TABLE import_job_items ADD COLUMN rollback_processed_at_utc TEXT',
        );
      }
      await database.execute(createImportJobItemsRollbackIndexSql);
    }
  }

  static Future<void> _ensureDuplicateCandidateSchema(dynamic database) async {
    if (!await _hasTable(database, 'duplicate_candidates')) {
      return;
    }
    final columns = (await database.rawQuery('PRAGMA table_info(duplicate_candidates)') as List)
        .cast<Map<String, Object?>>();
    final names = columns.map((column) => column['name'] as String? ?? '').toSet();
    final entityBIsNotNull = columns.any(
      (column) => column['name'] == 'entity_b_id' && (column['notnull'] as int? ?? 0) == 1,
    );
    if (entityBIsNotNull) {
      // The first Sprint 3 schema required entity_b_id. Rebuild it once so
      // existing v3 rows remain intact while an intra-file row can use the
      // new matched_candidate_id instead of violating the entity FK.
      for (final index in <String>[
        'idx_duplicate_candidates_status',
        'idx_duplicate_candidates_job',
      ]) {
        await database.execute('DROP INDEX IF EXISTS $index');
      }
      await database.execute('ALTER TABLE duplicate_candidates RENAME TO duplicate_candidates_legacy');
      await database.execute(createDuplicateCandidatesSql);
      await database.execute('''
INSERT INTO duplicate_candidates (
  id, job_id, entity_a_id, entity_b_id, matched_candidate_id, match_scope,
  source_candidate_id, source_row_json, match_reason, confidence_score,
  status, created_at_utc, resolved_at_utc
)
SELECT
  id, job_id, entity_a_id, entity_b_id, NULL, 'database',
  source_candidate_id, source_row_json, match_reason, confidence_score,
  status, created_at_utc, resolved_at_utc
FROM duplicate_candidates_legacy
''');
      await database.execute('DROP TABLE duplicate_candidates_legacy');
      await database.execute(createDuplicateCandidatesStatusIndexSql);
      await database.execute(createDuplicateCandidatesJobIndexSql);
      return;
    }
    if (!names.contains('matched_candidate_id')) {
      await database.execute('ALTER TABLE duplicate_candidates ADD COLUMN matched_candidate_id TEXT');
    }
    if (!names.contains('match_scope')) {
      await database.execute(
        "ALTER TABLE duplicate_candidates ADD COLUMN match_scope TEXT NOT NULL DEFAULT 'database' CHECK (match_scope IN ('database', 'intra_file'))",
      );
    }
  }

  static Future<bool> _hasTable(dynamic database, String name) async {
    final rows = (await database.rawQuery(
      "SELECT name FROM sqlite_master WHERE type IN ('table', 'virtual table') AND name = ?",
      <Object?>[name],
    ) as List);
    return rows.isNotEmpty;
  }

  static String _nowUtc() => DateTime.now().toUtc().toIso8601String();

  static String _utcIso(Object? value) {
    if (value is String && value.isNotEmpty) {
      final parsed = DateTime.tryParse(value);
      if (parsed != null) {
        return parsed.toUtc().toIso8601String();
      }
    }
    return _nowUtc();
  }
}
