import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;

import '../../../core/app_providers.dart';
import '../../../core/identity/identity_models.dart';
import '../../../core/theme/category_palette.dart';
import '../../../core/ui/app_copy.dart';
import '../../../core/ui/ltr_text.dart';
import '../../import/data/import_repository.dart';
import '../data/bulk_contact_exporter.dart';
import '../data/classification_repository.dart';
import '../domain/classification_models.dart';
import '../domain/classification_rule_engine.dart';

class ClassificationWorkshopPage extends ConsumerStatefulWidget {
  final List<String> initialSelectedIds;
  const ClassificationWorkshopPage({this.initialSelectedIds = const <String>[], super.key});

  @override
  ConsumerState<ClassificationWorkshopPage> createState() => _ClassificationWorkshopPageState();
}

class _ClassificationWorkshopPageState extends ConsumerState<ClassificationWorkshopPage> {
  WorkshopFilter _filter = const WorkshopFilter();
  ClassificationAction _action = ClassificationAction.assign;
  final Set<String> _selectedIds = <String>{};
  String _fromTagName = '';
  TrustLevel _trustLevel = TrustLevel.unknown;
  late final TextEditingController _tagController;
  bool _busy = false;
  bool _allMatchingSelected = false;
  bool? _expanded;
  int _done = 0;
  int _total = 0;

  bool get _showActions => _expanded ?? (_selectedIds.isNotEmpty || _allMatchingSelected);

  Stream<List<String>> _chunks(ClassificationRepository repository, int total) async* {
    final chunks = _allMatchingSelected
        ? repository.matchingEntityIdChunks(_filter)
        : Stream.fromIterable(ImportSqlLimits.chunkValues(_selectedIds.toList()));
    if (mounted) setState(() { _done = 0; _total = total; });
    try {
      await for (final ids in chunks) {
        yield ids;
        if (mounted) setState(() => _done += ids.length);
      }
    } finally {
      if (mounted) setState(() => _total = 0);
    }
  }
  String? _message;

  @override
  void initState() {
    super.initState();
    _selectedIds.addAll(widget.initialSelectedIds);
    _tagController = TextEditingController();
  }

  @override
  void dispose() {
    _tagController.dispose();
    super.dispose();
  }

  void _updateFilter(WorkshopFilter filter) {
    setState(() {
      _expanded = null;
      _filter = filter;
      _selectedIds.clear();
      _allMatchingSelected = false;
      _message = null;
    });
  }

  Future<void> _selectAllMatching() async {
    setState(() => _busy = true);
    try {
      final repository = await ref.read(classificationRepositoryProvider.future);
      final count = await repository.countMatching(_filter);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _expanded = null;
        _allMatchingSelected = true;
        _selectedIds.clear();
        _message = 'تم تحديد $count جهة مطابقة للفلتر الحالي.';
      });
    } catch (_) {
      if (mounted) setState(() { _busy = false; _message = 'تعذّر إكمال العملية. حاول مرة أخرى.'; });
    }
  }

  Future<void> _apply() async {
    if (_busy || (!_allMatchingSelected && _selectedIds.isEmpty)) return;
    final tagName = _tagController.text.trim();
    if (_action != ClassificationAction.clear && tagName.isEmpty) {
      setState(() => _message = 'اكتب اسم التصنيف قبل تطبيق الإجراء.');
      return;
    }
    setState(() { _busy = true; _message = null; });
    try {
      final repository = await ref.read(classificationRepositoryProvider.future);
      final total = _allMatchingSelected ? await repository.countMatching(_filter) : _selectedIds.length;
      var count = 0;
      if (total > 500) {
        await for (final ids in _chunks(repository, total)) {
          count += (await repository.applyBatch(entityIds: ids, action: _action, tagName: tagName,
              fromTagName: _action == ClassificationAction.move ? _fromTagName : null)).affectedCount;
        }
      } else {
        count = _allMatchingSelected
          ? await repository.applyBatchToFilter(
              filter: _filter,
              action: _action,
              tagName: tagName,
              fromTagName: _action == ClassificationAction.move ? _fromTagName : null,
            )
          : (await repository.applyBatch(
              entityIds: _selectedIds.toList(growable: false),
              action: _action,
              tagName: tagName,
              fromTagName: _action == ClassificationAction.move ? _fromTagName : null,
            )).affectedCount;
      }
      if (!mounted) return;
      setState(() {
        _busy = false;
        _expanded = null;
        _selectedIds.clear();
        _allMatchingSelected = false;
        _message = 'تم تطبيق الإجراء على $count جهة.';
      });
      _invalidateClassification();
    } catch (_) {
      if (mounted) setState(() { _busy = false; _message = 'تعذّر إكمال العملية. حاول مرة أخرى.'; });
    }
  }

  Future<void> _changeTrust() async {
    if (_busy) return;
    final allMatching = _allMatchingSelected;
    final ids = allMatching ? const <String>[] : _selectedIds.toList(growable: false);
    final repository = await ref.read(classificationRepositoryProvider.future);
    final count = allMatching ? await repository.countMatching(_filter) : ids.length;
    if (count == 0 || !mounted) return;
    var reason = '';
    if (trustLevelRequiresReason(_trustLevel)) {
      final controller = TextEditingController();
      final result = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('سبب تغيير مستوى الثقة'),
          content: TextField(controller: controller, autofocus: true, decoration: const InputDecoration(labelText: 'السبب')),
          actions: <Widget>[
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('إلغاء')),
            FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('متابعة')),
          ],
        ),
      );
      controller.dispose();
      if (result == null || result.trim().isEmpty) return;
      reason = result.trim();
    }
    final confirmed = await _confirmCount('تغيير مستوى الثقة', count);
    if (!confirmed || !mounted) return;
    setState(() { _busy = true; _message = null; });
    try {
      final contactsRepository = await ref.read(contactsRepositoryProvider.future);
      var changed = 0;
      if (allMatching || count > 500) {
        await for (final chunk in _chunks(repository, count)) {
          changed += await contactsRepository.setTrustLevelBatch(chunk, level: _trustLevel, reason: reason);
        }
      } else {
        changed = await contactsRepository.setTrustLevelBatch(ids, level: _trustLevel, reason: reason);
      }
      if (!mounted) return;
      setState(() { _busy = false; _selectedIds.clear(); _allMatchingSelected = false; _message = 'تم تحديث مستوى الثقة لـ $changed جهة.'; });
      _invalidateClassification();
    } catch (_) {
      if (mounted) setState(() { _busy = false; _message = 'تعذّر إكمال العملية. حاول مرة أخرى.'; });
    }
  }

  Future<void> _archive() async {
    final count = _allMatchingSelected
        ? await (await ref.read(classificationRepositoryProvider.future)).countMatching(_filter)
        : _selectedIds.length;
    if (count == 0 || _busy) return;
    final confirmed = await _confirmCount('أرشفة الجهات (يمكن استعادتها لاحقاً)', count);
    if (!confirmed || !mounted) return;
    setState(() { _busy = true; _message = null; });
    try {
      final repository = await ref.read(classificationRepositoryProvider.future);
      var archived = 0;
      if (count > 500) {
        await for (final ids in _chunks(repository, count)) {
          archived += await repository.archiveEntityIds(ids);
        }
      } else {
        archived = _allMatchingSelected
          ? await repository.archiveMatchingFilter(_filter)
          : await repository.archiveEntityIds(_selectedIds);
      }
      if (!mounted) return;
      setState(() { _busy = false; _selectedIds.clear(); _allMatchingSelected = false; _message = 'تمت أرشفة $archived جهة بأمان.'; });
      _invalidateClassification();
    } catch (_) {
      if (mounted) setState(() { _busy = false; _message = 'تعذّر إكمال العملية. حاول مرة أخرى.'; });
    }
  }

  Future<void> _export(bool asVcf) async {
    if (!_allMatchingSelected && _selectedIds.isEmpty) return;
    setState(() => _busy = true);
    try {
    final database = await ref.read(encryptedDatabaseProvider.future);
    final stamp = DateTime.now().toUtc().millisecondsSinceEpoch;
    final baseName = 'tawasul_contacts_$stamp';
    final exporter = BulkContactExporter(database.database);
      late final File file;
      if (_allMatchingSelected || _selectedIds.length > 500) {
        final repository = await ref.read(classificationRepositoryProvider.future);
        final chunks = _chunks(repository, _allMatchingSelected ? await repository.countMatching(_filter) : _selectedIds.length);
        file = asVcf
            ? await exporter.exportVcfChunks(directory: path.dirname(database.databasePath), fileName: baseName, entityIdChunks: chunks)
            : await exporter.exportCsvChunks(directory: path.dirname(database.databasePath), fileName: baseName, entityIdChunks: chunks);
      } else {
        final ids = _selectedIds.toList(growable: false);
        file = asVcf
            ? await exporter.exportVcf(directory: path.dirname(database.databasePath), fileName: baseName, entityIds: ids)
            : await exporter.exportCsv(directory: path.dirname(database.databasePath), fileName: baseName, entityIds: ids);
      }
      if (!mounted) return;
      setState(() => _message = 'تم إنشاء ملف التصدير محلياً.');
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: LtrText(path.basename(file.path))));
    } catch (_) {
      if (mounted) setState(() => _message = 'تعذّر إكمال العملية. حاول مرة أخرى.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirmCount(String title, int count) async {
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(title),
            content: Text('سيتم تطبيق الإجراء على $count جهة نشطة. هل تريد المتابعة؟'),
            actions: <Widget>[
              TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('إلغاء')),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('تأكيد')),
            ],
          ),
        ) ??
        false;
  }

  void _invalidateClassification() {
    ref.invalidate(workshopContactsProvider(_filter));
    ref.invalidate(classificationScanProvider);
    ref.invalidate(categoryCountsProvider);
    ref.invalidate(dashboardDecisionCountsProvider);
    ref.invalidate(tagsProvider);
    ref.invalidate(contactsProvider(''));
    ref.invalidate(dashboardContactCountProvider);
    ref.invalidate(dashboardDecisionCountsProvider);
    ref.invalidate(dashboardRecentContactsProvider);
    ref.invalidate(recentClassificationHistoryProvider);
  }

  Future<void> _acknowledgeAdoption() async {
    final db = await ref.read(encryptedDatabaseProvider.future);
    await db.database.update('app_settings', <String, Object?>{
      'value': '1',
      'updated_at_utc': DateTime.now().toUtc().toIso8601String(),
    }, where: 'key = ?', whereArgs: const <Object?>['sprint3a_adoption_summary_acked']);
    ref.invalidate(categoryAdoptionSummaryProvider);
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('مركز التحكم بالجهات'),
          bottom: const TabBar(isScrollable: true, tabs: <Widget>[
            Tab(text: 'التحكم الجماعي'),
            Tab(text: 'القواعد والاقتراحات'),
            Tab(text: 'السجل'),
          ]),
        ),
        body: TabBarView(children: <Widget>[
          _buildBulkTab(),
          _buildRulesTab(),
          _buildHistoryTab(),
        ]),
      ),
    );
  }

  Widget _buildBulkTab() {
    final contacts = ref.watch(workshopContactsProvider(_filter));
    final tags = ref.watch(tagsProvider);
    final jobs = ref.watch(importJobsProvider);
    final counts = ref.watch(categoryCountsProvider);
    final adoptionSummary = ref.watch(categoryAdoptionSummaryProvider).maybeWhen(
      data: (summary) => summary,
      orElse: () => null,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (adoptionSummary != null)
          CategoryAdoptionSummaryBanner(
            summary: adoptionSummary,
            onAcknowledge: _acknowledgeAdoption,
          ),
        Expanded(
          flex: _showActions ? 3 : 1,
          child: AbsorbPointer(absorbing: _busy, child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[
                    const Text('صفِّ الجهات النشطة ثم طبّق إجراءً جماعياً مؤكداً.'),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(children: WorkshopScope.values.map((scope) => Padding(
                        padding: const EdgeInsetsDirectional.only(end: 5),
                        child: ChoiceChip(
                          label: Text(_scopeLabel(scope)),
                          selected: _filter.scope == scope,
                          onSelected: _busy ? null : (_) => _updateFilter(WorkshopFilter(scope: scope)),
                        ),
                      )).toList(growable: false)),
                    ),
                    if (_filter.scope == WorkshopScope.ftsSearch)
                      TextFormField(
                        key: const ValueKey<String>('workshop-search'),
                        initialValue: _filter.query,
                        decoration: const InputDecoration(labelText: 'البحث النصي', isDense: true),
                        onFieldSubmitted: (value) => _updateFilter(WorkshopFilter(scope: WorkshopScope.ftsSearch, query: value.trim())),
                      ),
                    if (_filter.scope == WorkshopScope.operatorPrefix)
                      TextFormField(
                        key: const ValueKey<String>('workshop-prefix'),
                        initialValue: _filter.prefix,
                        textDirection: TextDirection.ltr,
                        decoration: const InputDecoration(labelText: 'بادئة الرقم', hintText: '+96777', isDense: true),
                        onFieldSubmitted: (value) => _updateFilter(WorkshopFilter(scope: WorkshopScope.operatorPrefix, prefix: value.trim())),
                      ),
                    if (_filter.scope == WorkshopScope.importBatch)
                      jobs.maybeWhen(
                        data: (items) => DropdownButtonFormField<String>(
                          initialValue: _filter.batchId.isEmpty ? null : _filter.batchId,
                          decoration: const InputDecoration(labelText: 'دفعة الاستيراد', isDense: true),
                          items: items.map((job) => DropdownMenuItem(value: job.id, child: LtrText(job.sourceLabel))).toList(growable: false),
                          onChanged: (value) => _updateFilter(WorkshopFilter(scope: WorkshopScope.importBatch, batchId: value ?? '')),
                        ),
                        orElse: () => const SizedBox.shrink(),
                      ),
                    if (_filter.scope == WorkshopScope.category)
                      tags.maybeWhen(
                        data: (items) => DropdownButtonFormField<String>(
                          initialValue: _filter.categoryId.isEmpty ? null : _filter.categoryId,
                          decoration: const InputDecoration(labelText: 'التصنيف', isDense: true),
                          items: items.map((tag) => DropdownMenuItem(value: tag.id, child: Text(tag.name))).toList(growable: false),
                          onChanged: (value) => _updateFilter(WorkshopFilter(scope: WorkshopScope.category, categoryId: value ?? '')),
                        ),
                        orElse: () => const SizedBox.shrink(),
                      ),
                    if (_filter.scope == WorkshopScope.trustTier)
                      DropdownButtonFormField<String>(
                        initialValue: _filter.trustValue.isEmpty ? null : _filter.trustValue,
                        decoration: const InputDecoration(labelText: 'مستوى الثقة', isDense: true),
                        items: const <TrustLevel>[TrustLevel.veryTrusted, TrustLevel.trusted, TrustLevel.unknown, TrustLevel.suspicious, TrustLevel.blocked]
                            .map((level) => DropdownMenuItem(value: trustLevelValue(level), child: Text(trustLevelLabel(context, level))))
                            .toList(growable: false),
                        onChanged: (value) => _updateFilter(WorkshopFilter(scope: WorkshopScope.trustTier, trustValue: value ?? '')),
                      ),
                    counts.when(
                      data: (value) => Text(
                        '${tags.maybeWhen(data: (items) => items.map((tag) => '${tag.name}: ${value[tag.name] ?? 0}').join('  ·  '), orElse: () => '')}  ·  غير مصنف: ${value['غير مصنف'] ?? 0}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      loading: () => const SizedBox.shrink(),
                      error: (_, _) => const SizedBox.shrink(),
                    ),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Card(child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[
                      TextButton.icon(onPressed: _busy ? null : () => setState(() => _expanded = !_showActions),
                        icon: Icon(_showActions ? Icons.expand_less : Icons.expand_more), label: const Text('إجراءات جماعية')),
                      Wrap(spacing: 6, runSpacing: 4, children: <Widget>[
                        OutlinedButton.icon(
                          key: const ValueKey<String>('select-all-matching'),
                          onPressed: _busy ? null : _selectAllMatching,
                          icon: const Icon(Icons.select_all),
                          label: const Text('تحديد الكل حسب الفلتر'),
                        ),
                        TextButton(onPressed: _busy ? null : () => setState(() { _expanded = null; _allMatchingSelected = false; _selectedIds.clear(); }), child: const Text('إلغاء التحديد')),
                      ]),
                      if (_showActions) ...[
                      DropdownButtonFormField<ClassificationAction>(
                        isExpanded: true,
                        initialValue: _action,
                        decoration: const InputDecoration(labelText: 'تصنيف جماعي', isDense: true),
                        items: const <DropdownMenuItem<ClassificationAction>>[
                          DropdownMenuItem(value: ClassificationAction.assign, child: Text('إضافة تصنيف')),
                          DropdownMenuItem(value: ClassificationAction.remove, child: Text('إزالة تصنيف محدد')),
                          DropdownMenuItem(value: ClassificationAction.move, child: Text('نقل تصنيف مع حفظ البقية')),
                          DropdownMenuItem(value: ClassificationAction.clear, child: Text('إزالة كل التصنيفات')),
                        ],
                        onChanged: _busy ? null : (value) { if (value != null) setState(() => _action = value); },
                      ),
                      if (_action == ClassificationAction.move)
                        tags.maybeWhen(
                          data: (items) => DropdownButtonFormField<String>(
                            initialValue: _fromTagName.isEmpty ? null : _fromTagName,
                            decoration: const InputDecoration(labelText: 'التصنيف المنقول منه', isDense: true),
                            items: items.map((tag) => DropdownMenuItem(value: tag.name, child: Text(tag.name))).toList(growable: false),
                            onChanged: (value) => setState(() => _fromTagName = value ?? ''),
                          ),
                          orElse: () => const SizedBox.shrink(),
                        ),
                      const SizedBox(height: 16),
                      TextFormField(
                        key: const ValueKey<String>('workshop-tag'),
                        controller: _tagController,
                        enabled: _action != ClassificationAction.clear && !_busy,
                        decoration: const InputDecoration(labelText: 'اسم التصنيف', isDense: true),
                      ),
                      tags.maybeWhen(
                        data: (items) => Wrap(spacing: 5, children: items.take(8).map((tag) => ActionChip(
                          avatar: Icon(CategoryPalette.resolve(tag.slug, storedHex: tag.colorHex).icon, color: CategoryPalette.resolve(tag.slug, storedHex: tag.colorHex).color),
                          label: Text(tag.name), onPressed: _busy ? null : () => setState(() { _tagController.text = tag.name; }),
                        )).toList(growable: false)),
                        orElse: () => const SizedBox.shrink(),
                      ),
                      Row(children: <Widget>[
                        Expanded(child: Text('المحدد: ${_allMatchingSelected ? 'كل الجهات المطابقة' : _selectedIds.length}')),
                        FilledButton.icon(
                          key: const ValueKey<String>('workshop-apply'),
                          onPressed: _busy || (!_allMatchingSelected && _selectedIds.isEmpty) ? null : _apply,
                          icon: const Icon(Icons.playlist_add_check_outlined),
                          label: const Text('تطبيق'),
                        ),
                      ]),
                      const Divider(),
                      Row(children: <Widget>[
                        Expanded(child: DropdownButtonFormField<TrustLevel>(
                          isExpanded: true,
                          initialValue: _trustLevel,
                          decoration: const InputDecoration(labelText: 'مستوى الثقة الجماعي', isDense: true),
                          items: const <TrustLevel>[TrustLevel.veryTrusted, TrustLevel.trusted, TrustLevel.unknown, TrustLevel.suspicious, TrustLevel.blocked]
                              .map((level) => DropdownMenuItem(value: level, child: Text(trustLevelLabel(context, level))))
                              .toList(growable: false),
                          onChanged: _busy ? null : (value) { if (value != null) setState(() => _trustLevel = value); },
                        )),
                        const SizedBox(width: 8),
                        FilledButton(onPressed: _busy ? null : _changeTrust, child: const Text('تغيير الثقة')),
                      ]),
                      Wrap(spacing: 6, children: <Widget>[
                        OutlinedButton.icon(onPressed: _busy ? null : _archive, icon: const Icon(Icons.archive_outlined), label: const Text('أرشفة آمنة')),
                        OutlinedButton.icon(onPressed: _busy ? null : () => _export(false), icon: const Icon(Icons.table_view_outlined), label: const Text('تصدير CSV')),
                        OutlinedButton.icon(onPressed: _busy ? null : () => _export(true), icon: const Icon(Icons.contact_page_outlined), label: const Text('تصدير VCF')),
                        TextButton.icon(onPressed: _busy ? null : _showCategoryEditor, icon: const Icon(Icons.category_outlined), label: const Text('إدارة التصنيفات')),
                      ]),
                      ],
                    ]),
                  )),
                ),
              ],
            ),
          )),
        ),
        if (_busy && _total > 500) ...[
          LinearProgressIndicator(value: (_done / _total).clamp(0.0, 1.0)),
          Text('تم ${bulkNumber(_done)} من ${bulkNumber(_total)} • الأزرار معطلة أثناء التنفيذ'),
        ],
        if (_message != null) Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3), child: Text(_message!)),
        Expanded(flex: 2, child: contacts.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (error, _) => Center(child: Text('تعذّر إكمال العملية. حاول مرة أخرى.')),
          data: (items) => items.isEmpty
              ? const Center(child: Text('لا توجد جهات اتصال مطابقة لهذا الفلتر.'))
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                  itemCount: items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 4),
                  itemBuilder: (context, index) {
                    final contact = items[index];
                    final isPhoneName = RegExp(r'^[\s+()\-0-9٠-٩۰-۹]+$').hasMatch(contact.displayName) &&
                        RegExp(r'[0-9٠-٩۰-۹]').hasMatch(contact.displayName);
                    return Card(child: CheckboxListTile(
                      key: ValueKey<String>('workshop-contact-${contact.id}'),
                      value: _allMatchingSelected || _selectedIds.contains(contact.id),
                      onChanged: _busy || _allMatchingSelected ? null : (selected) => setState(() {
                        _expanded = null;
                        if (selected == true) { _selectedIds.add(contact.id); } else { _selectedIds.remove(contact.id); }
                      }),
                      title: isPhoneName ? LtrText(contact.displayName) : Text(contact.displayName),
                      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
                        Align(alignment: Alignment.centerLeft, child: LtrText(contact.primaryPhone)),
                        Text(contact.isUncategorized ? 'بدون تصنيف' : 'التصنيفات: ${contact.tagNames.join('، ')}'),
                        if (contact.operatorPrefix.isNotEmpty)
                          Wrap(children: [const Text('البادئة: '), LtrText(contact.operatorPrefix)])
                        else if (contact.primaryPhone.isNotEmpty)
                          Text(syntaxLabel(contact.syntax.syntaxClass)),
                      ]),
                    ));
                  },
                ),
        )),
      ],
    );
  }

  Widget _buildRulesTab() {
    final rules = ref.watch(classificationRulesListProvider);
    final scan = ref.watch(classificationScanProvider);
    return ListView(padding: const EdgeInsets.all(12), children: <Widget>[
      Row(children: <Widget>[
        Expanded(child: Text('قواعد محلية حتمية — لا يُعتمد أي اقتراح تلقائياً.', style: Theme.of(context).textTheme.titleSmall)),
        IconButton(tooltip: 'إضافة قاعدة', onPressed: _showRuleEditor, icon: const Icon(Icons.add)),
        IconButton(tooltip: 'إعادة فحص', onPressed: () => ref.invalidate(classificationScanProvider), icon: const Icon(Icons.refresh)),
      ]),
      rules.when(
        data: (items) => Column(children: items.map((rule) => Card(
          child: ListTile(
            title: Text(rule.name),
            subtitle: Text('${arabicKey(rule.matchField)} · ${arabicKey(rule.matchOperator)} · ${rule.matchField == 'phone_syntax_class' ? arabicKey(rule.matchPattern) : rule.matchPattern}'),
            leading: Switch(value: rule.isEnabled, onChanged: (value) => _setRuleEnabled(rule.id, value)),
            trailing: IconButton(onPressed: () => _deleteRule(rule.id), icon: const Icon(Icons.delete_outline)),
          ),
        )).toList(growable: false)),
        loading: () => const LinearProgressIndicator(),
        error: (error, _) => Text('تعذّر إكمال العملية. حاول مرة أخرى.'),
      ),
      const SizedBox(height: 10),
      scan.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Text('تعذّر إكمال العملية. حاول مرة أخرى.'),
        data: (result) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[
          Text(result.groupedCategoryCounts.entries.map((entry) => 'تم العثور على ${entry.value} في ${entry.key}').join('، ')),
          Text('تقييمات القواعد: ${result.ruleEvaluations}'),
          Wrap(spacing: 8, children: <Widget>[
            FilledButton(onPressed: result.suggestions.isEmpty ? null : () => _confirmAndAcceptAll(result), child: const Text('اعتماد الكل')),
            for (final entry in result.groupedCategoryCounts.entries)
              OutlinedButton(onPressed: () => _confirmAndAcceptCategory(result, entry.key), child: Text('اعتماد فئة: ${entry.key}')),
          ]),
          for (final suggestion in result.suggestions)
            Card(child: ListTile(
              title: Text(suggestion.categoryName),
              subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
                Text('القاعدة: ${suggestion.ruleName}'),
                Text('قوة التطابق: ${suggestion.matchStrength.arabicLabel}'),
              ]),
              trailing: Wrap(spacing: 2, children: <Widget>[
                IconButton(tooltip: 'قبول', onPressed: () => _acceptOne(suggestion), icon: const Icon(Icons.check)),
                IconButton(tooltip: 'تعديل وقبول', onPressed: () => _editAccept(suggestion), icon: const Icon(Icons.edit_outlined)),
                IconButton(tooltip: 'رفض', onPressed: () => _dismiss(suggestion), icon: const Icon(Icons.close)),
              ]),
            )),
        ]),
      ),
    ]);
  }

  Widget _buildHistoryTab() {
    final history = ref.watch(recentClassificationHistoryProvider);
    return history.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (error, _) => Center(child: Text('تعذّر إكمال العملية. حاول مرة أخرى.')),
      data: (rows) => rows.isEmpty
          ? const Center(child: Text('لا يوجد سجل تصنيف بعد.'))
          : ListView.builder(
              itemCount: rows.length,
              itemBuilder: (context, index) {
                final row = rows[index];
                return ListTile(
                  leading: const Icon(Icons.history),
                  title: Text('${arabicKey(row['action'])} · ${row['category_name_snapshot']}'),
                  subtitle: Text('${arabicKey(row['source'])} · ${localArabicTime(row['changed_at_utc'])}'),
                );
              },
            ),
    );
  }

  Future<void> _showCategoryEditor() async {
    final tags = await ref.read(tagsProvider.future);
    if (!mounted) return;
    await showModalBottomSheet<void>(context: context, useSafeArea: true, isScrollControlled: true, builder: (context) {
      final controller = TextEditingController();
      return SafeArea(child: Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(context).viewInsets.bottom + 16),
        child: Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
          const Text('إدارة التصنيفات'),
          TextField(controller: controller, decoration: const InputDecoration(labelText: 'اسم تصنيف جديد')),
          FilledButton(onPressed: () async {
            final repo = await ref.read(classificationRepositoryProvider.future);
            await repo.createCategory(controller.text);
            if (context.mounted) Navigator.pop(context);
            ref.invalidate(tagsProvider);
            ref.invalidate(categoryCountsProvider);
            ref.invalidate(dashboardDecisionCountsProvider);
          }, child: const Text('إضافة')),
          Flexible(child: ListView(shrinkWrap: true, children: tags.map((tag) => ListTile(
            title: Text(tag.name),
            subtitle: Text(tag.isSystem ? 'تصنيف نظام' : 'تصنيف مخصص'),
            trailing: PopupMenuButton<String>(
              onSelected: (action) async {
                final repository = await ref.read(classificationRepositoryProvider.future);
                if (action == 'rename') {
                  final name = await _textPrompt('إعادة تسمية التصنيف', tag.name);
                  if (name != null) await repository.renameCategory(tag.id, name);
                } else if (action == 'delete') {
                  final count = await ref.read(categoryCountsProvider.future);
                  final number = count[tag.name] ?? 0;
                  if (await _confirmCount('حذف التصنيف مع الاحتفاظ بالجهات', number)) {
                    await repository.deleteCategory(tag.id);
                  }
                }
                ref.invalidate(tagsProvider);
                ref.invalidate(categoryCountsProvider);
                ref.invalidate(dashboardDecisionCountsProvider);
                ref.invalidate(workshopContactsProvider(_filter));
              },
              itemBuilder: (_) => const <PopupMenuEntry<String>>[
                PopupMenuItem(value: 'rename', child: Text('إعادة تسمية')),
                PopupMenuItem(value: 'delete', child: Text('حذف التصنيف')),
              ],
            ),
          )).toList(growable: false))),
        ]),
      ));
    });
  }

  Future<String?> _textPrompt(String title, String initial) async {
    final controller = TextEditingController(text: initial);
    final result = await showDialog<String>(context: context, builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(controller: controller, autofocus: true),
      actions: <Widget>[
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('إلغاء')),
        FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: const Text('حفظ')),
      ],
    ));
    controller.dispose();
    return result;
  }

  Future<void> _showRuleEditor() async {
    final tags = await ref.read(tagsProvider.future);
    if (!mounted || tags.isEmpty) return;
    final nameController = TextEditingController();
    final patternController = TextEditingController();
    String categoryId = tags.first.id;
    String field = 'display_name';
    String matchOperator = 'contains';
    String? appliesTo;
    await showDialog<void>(context: context, builder: (context) => StatefulBuilder(builder: (context, setDialogState) => AlertDialog(
      title: const Text('قاعدة تصنيف محلية'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
        TextField(controller: nameController, decoration: const InputDecoration(labelText: 'اسم القاعدة')),
        TextField(controller: patternController, decoration: const InputDecoration(labelText: 'نمط المطابقة')),
        DropdownButtonFormField<String>(initialValue: categoryId, items: tags.map((tag) => DropdownMenuItem(value: tag.id, child: Text(tag.name))).toList(), onChanged: (value) { if (value != null) setDialogState(() => categoryId = value); }),
        DropdownButtonFormField<String>(initialValue: field, items: const <String>['display_name','organization','job_title','city','email_domain','phone_syntax_class','phone_prefix','notes'].map((value) => DropdownMenuItem(value: value, child: Text(arabicKey(value)))).toList(), onChanged: (value) { if (value != null) setDialogState(() => field = value); }),
        DropdownButtonFormField<String>(initialValue: matchOperator, items: const <String>['contains','starts_with','equals','honorific_match'].map((value) => DropdownMenuItem(value: value, child: Text(arabicKey(value)))).toList(), onChanged: (value) { if (value != null) setDialogState(() => matchOperator = value); }),
        DropdownButtonFormField<String?>(initialValue: appliesTo, items: const <DropdownMenuItem<String?>>[
          DropdownMenuItem(value: null, child: Text('كل أنواع الجهات')),
          DropdownMenuItem(value: 'person', child: Text('person')),
          DropdownMenuItem(value: 'organization', child: Text('organization')),
          DropdownMenuItem(value: 'place', child: Text('place')),
          DropdownMenuItem(value: 'project', child: Text('project')),
          DropdownMenuItem(value: 'other', child: Text('other')),
        ], onChanged: (value) => setDialogState(() => appliesTo = value)),
      ])),
      actions: <Widget>[
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('إلغاء')),
        FilledButton(onPressed: () async {
          final repo = await ref.read(classificationRulesRepositoryProvider.future);
          await repo.createRule(name: nameController.text, targetCategoryId: categoryId, matchField: field, matchOperator: matchOperator, matchPattern: patternController.text, appliesTo: appliesTo);
          if (context.mounted) Navigator.pop(context);
          ref.invalidate(classificationRulesRepositoryProvider);
          ref.invalidate(classificationRulesListProvider);
          ref.invalidate(classificationScanProvider);
        }, child: const Text('حفظ القاعدة')),
      ],
    )));
    nameController.dispose();
    patternController.dispose();
  }

  Future<void> _setRuleEnabled(String id, bool value) async {
    final repository = await ref.read(classificationRulesRepositoryProvider.future);
    await repository.setEnabled(id, value);
    ref.invalidate(classificationRulesListProvider);
    ref.invalidate(classificationScanProvider);
  }

  Future<void> _deleteRule(String id) async {
    final repository = await ref.read(classificationRulesRepositoryProvider.future);
    await repository.deleteRule(id);
    ref.invalidate(classificationRulesListProvider);
    ref.invalidate(classificationScanProvider);
  }

  Future<void> _confirmAndAcceptAll(ClassificationScanResult result) async {
    if (!await _confirmCount('اعتماد كل الاقتراحات', result.suggestions.length)) return;
    final repository = await ref.read(classificationRulesRepositoryProvider.future);
    final count = await repository.acceptAll(result.suggestions);
    if (!mounted) return;
    setState(() => _message = 'تم اعتماد $count اقتراحاً بعد التأكيد.');
    _invalidateClassification();
  }

  Future<void> _confirmAndAcceptCategory(ClassificationScanResult result, String name) async {
    final suggestions = result.suggestions.where((item) => item.categoryName == name).toList(growable: false);
    if (!await _confirmCount('اعتماد اقتراحات $name', suggestions.length)) return;
    final repository = await ref.read(classificationRulesRepositoryProvider.future);
    final count = await repository.acceptCategory(suggestions, categoryId: suggestions.first.categoryId);
    if (!mounted) return;
    setState(() => _message = 'تم اعتماد $count اقتراحاً للفئة المحددة.');
    _invalidateClassification();
  }

  Future<void> _acceptOne(ClassificationSuggestion suggestion) async {
    final repository = await ref.read(classificationRulesRepositoryProvider.future);
    await repository.acceptOne(suggestion);
    _invalidateClassification();
  }

  Future<void> _editAccept(ClassificationSuggestion suggestion) async {
    final tags = await ref.read(tagsProvider.future);
    if (!mounted || tags.isEmpty) return;
    String selected = suggestion.categoryId;
    final category = await showDialog<String>(context: context, builder: (context) => StatefulBuilder(builder: (context, setState) => AlertDialog(
      title: const Text('تعديل التصنيف ثم القبول'),
      content: DropdownButtonFormField<String>(initialValue: selected, items: tags.map((tag) => DropdownMenuItem(value: tag.id, child: Text(tag.name))).toList(), onChanged: (value) { if (value != null) setState(() => selected = value); }),
      actions: <Widget>[
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('إلغاء')),
        FilledButton(onPressed: () => Navigator.pop(context, selected), child: const Text('قبول')),
      ],
    )));
    if (category == null) return;
    final repository = await ref.read(classificationRulesRepositoryProvider.future);
    await repository.acceptOne(suggestion, editedCategoryId: category);
    _invalidateClassification();
  }

  Future<void> _dismiss(ClassificationSuggestion suggestion) async {
    final repository = await ref.read(classificationRulesRepositoryProvider.future);
    await repository.dismiss(suggestion);
    ref.invalidate(classificationScanProvider);
  }

  String _scopeLabel(WorkshopScope scope) => switch (scope) {
        WorkshopScope.all => 'الكل',
        WorkshopScope.uncategorized => 'غير مصنف',
        WorkshopScope.importBatch => 'حسب دفعة',
        WorkshopScope.operatorPrefix => 'حسب البادئة',
        WorkshopScope.ftsSearch => 'البحث النصي',
        WorkshopScope.category => 'حسب التصنيف',
        WorkshopScope.trustTier => 'حسب الثقة',
      };
}

class CategoryAdoptionSummaryBanner extends StatelessWidget {
  const CategoryAdoptionSummaryBanner({
    required this.summary,
    required this.onAcknowledge,
    super.key,
  });

  final Map<String, int> summary;
  final VoidCallback onAcknowledge;

  @override
  Widget build(BuildContext context) => MaterialBanner(
        content: Text(
          'تم تبنّي ${summary['adopted']} تصنيفاً قائماً وإضافة ${summary['added']} تصنيفاً افتراضياً',
        ),
        actions: <Widget>[
          TextButton(onPressed: onAcknowledge, child: const Text('حسناً')),
        ],
      );
}
