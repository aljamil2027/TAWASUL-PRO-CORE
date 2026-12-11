import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/app_providers.dart';
import '../../../core/ui/ltr_text.dart';
import '../domain/classification_models.dart';

/// ورشة التصنيف — fast bulk categorization with local filters and atomic
/// 500-row tag transactions.
class ClassificationWorkshopPage extends ConsumerStatefulWidget {
  const ClassificationWorkshopPage({super.key});

  @override
  ConsumerState<ClassificationWorkshopPage> createState() =>
      _ClassificationWorkshopPageState();
}

class _ClassificationWorkshopPageState
    extends ConsumerState<ClassificationWorkshopPage> {
  WorkshopFilter _filter = const WorkshopFilter();
  ClassificationAction _action = ClassificationAction.assign;
  final Set<String> _selectedIds = <String>{};
  String _tagName = '';
  late final TextEditingController _tagController;
  bool _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _tagController = TextEditingController();
  }

  @override
  void dispose() {
    _tagController.dispose();
    super.dispose();
  }

  void _updateFilter(WorkshopFilter filter) {
    setState(() {
      _filter = filter;
      _selectedIds.clear();
      _message = null;
    });
  }

  Future<void> _apply() async {
    if (_busy || _selectedIds.isEmpty) {
      return;
    }
    if (_action != ClassificationAction.clear && _tagName.trim().isEmpty) {
      setState(() => _message = 'اكتب اسم التصنيف قبل تطبيق الإجراء.');
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final repository = await ref.read(classificationRepositoryProvider.future);
      final result = await repository.applyBatch(
        entityIds: _selectedIds.toList(growable: false),
        action: _action,
        tagName: _tagName,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _busy = false;
        _selectedIds.clear();
        _message = 'تم تطبيق الإجراء على ${result.affectedCount} سجل.';
      });
      ref.invalidate(workshopContactsProvider(_filter));
      ref.invalidate(tagsProvider);
      ref.invalidate(contactsProvider(''));
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _busy = false;
        _message = error.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final contacts = ref.watch(workshopContactsProvider(_filter));
    final tags = ref.watch(tagsProvider);
    final jobs = ref.watch(importJobsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('ورشة التصنيف')),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                const Text('صفِّ جهات الاتصال ثم اختر التصنيف وطبّقه على المحدد دفعة واحدة.'),
                const SizedBox(height: 10),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: WorkshopScope.values
                        .map(
                          (scope) => Padding(
                            padding: const EdgeInsetsDirectional.only(end: 6),
                            child: ChoiceChip(
                              label: Text(_scopeLabel(scope)),
                              selected: _filter.scope == scope,
                              onSelected: (_) => _updateFilter(
                                WorkshopFilter(scope: scope),
                              ),
                            ),
                          ),
                        )
                        .toList(growable: false),
                  ),
                ),
                if (_filter.scope == WorkshopScope.ftsSearch) ...<Widget>[
                  const SizedBox(height: 10),
                  TextFormField(
                    key: const ValueKey<String>('workshop-search'),
                    initialValue: _filter.query,
                    decoration: const InputDecoration(
                      labelText: 'بحث FTS5 في الأسماء والملاحظات والتصنيفات',
                      isDense: true,
                    ),
                    onFieldSubmitted: (value) => _updateFilter(
                      WorkshopFilter(scope: WorkshopScope.ftsSearch, query: value.trim()),
                    ),
                  ),
                ],
                if (_filter.scope == WorkshopScope.operatorPrefix) ...<Widget>[
                  const SizedBox(height: 10),
                  TextFormField(
                    key: const ValueKey<String>('workshop-prefix'),
                    initialValue: _filter.prefix,
                    textDirection: TextDirection.ltr,
                    decoration: const InputDecoration(
                      labelText: 'بادئة المشغّل / الرقم',
                      hintText: '+96777',
                      isDense: true,
                    ),
                    onFieldSubmitted: (value) => _updateFilter(
                      WorkshopFilter(scope: WorkshopScope.operatorPrefix, prefix: value.trim()),
                    ),
                  ),
                ],
                if (_filter.scope == WorkshopScope.importBatch) ...<Widget>[
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    initialValue: _filter.batchId.isEmpty ? null : _filter.batchId,
                    decoration: const InputDecoration(
                      labelText: 'دفعة الاستيراد',
                      isDense: true,
                    ),
                    items: jobs.maybeWhen(
                      data: (items) => items
                          .map(
                            (job) => DropdownMenuItem<String>(
                              value: job.id,
                              child: LtrText(job.sourceLabel),
                            ),
                          )
                          .toList(growable: false),
                      orElse: () => <DropdownMenuItem<String>>[],
                    ),
                    onChanged: (value) => _updateFilter(
                      WorkshopFilter(
                        scope: WorkshopScope.importBatch,
                        batchId: value ?? '',
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Text('الإجراء الجماعي', style: Theme.of(context).textTheme.titleSmall),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<ClassificationAction>(
                      initialValue: _action,
                      isDense: true,
                      decoration: const InputDecoration(labelText: 'نوع الإجراء'),
                      items: const <DropdownMenuItem<ClassificationAction>>[
                        DropdownMenuItem(
                          value: ClassificationAction.assign,
                          child: Text('إضافة تصنيف'),
                        ),
                        DropdownMenuItem(
                          value: ClassificationAction.move,
                          child: Text('نقل / استبدال التصنيفات'),
                        ),
                        DropdownMenuItem(
                          value: ClassificationAction.clear,
                          child: Text('إزالة كل التصنيفات'),
                        ),
                      ],
                      onChanged: (value) {
                        if (value != null) {
                          setState(() => _action = value);
                        }
                      },
                    ),
                    const SizedBox(height: 8),
                    TextFormField(
                      key: const ValueKey<String>('workshop-tag'),
                      controller: _tagController,
                      enabled: _action != ClassificationAction.clear && !_busy,
                      decoration: const InputDecoration(
                        labelText: 'اسم التصنيف / الوسم',
                        isDense: true,
                      ),
                      onChanged: (value) => _tagName = value,
                    ),
                    const SizedBox(height: 6),
                    tags.when(
                      loading: () => const SizedBox.shrink(),
                      error: (_, _) => const SizedBox.shrink(),
                      data: (items) => Wrap(
                        spacing: 6,
                        children: items
                            .take(6)
                            .map(
                              (tag) => ActionChip(
                                label: Text(tag.name),
                                onPressed: _busy
                                    ? null
                                    : () => setState(() {
                                          _tagName = tag.name;
                                          _tagController.text = tag.name;
                                        }),
                              ),
                            )
                            .toList(growable: false),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: <Widget>[
                        Expanded(child: Text('المحدد: ${_selectedIds.length}')),
                        FilledButton.icon(
                          onPressed: _busy || _selectedIds.isEmpty ? null : _apply,
                          icon: const Icon(Icons.playlist_add_check_outlined),
                          label: const Text('تطبيق على المحدد'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_message != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(_message!, style: Theme.of(context).textTheme.bodySmall),
            ),
          Expanded(
            child: contacts.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => Center(child: Text(error.toString())),
              data: (items) {
                if (items.isEmpty) {
                  return const Center(child: Text('لا توجد جهات اتصال مطابقة لهذا الفلتر.'));
                }
                return ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                  itemCount: items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 4),
                  itemBuilder: (context, index) {
                    final contact = items[index];
                    return Card(
                      child: CheckboxListTile(
                        value: _selectedIds.contains(contact.id),
                        onChanged: _busy
                            ? null
                            : (selected) {
                                setState(() {
                                  if (selected == true) {
                                    _selectedIds.add(contact.id);
                                  } else {
                                    _selectedIds.remove(contact.id);
                                  }
                                });
                              },
                        title: Text(contact.displayName),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Directionality(
                              textDirection: TextDirection.ltr,
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Text(contact.primaryPhone),
                              ),
                            ),
                            Text(
                              contact.isUncategorized
                                  ? 'بدون تصنيف'
                                  : 'التصنيفات: ${contact.tagNames.join('، ')}',
                            ),
                            if (contact.operatorPrefix.isNotEmpty)
                              Directionality(
                                textDirection: TextDirection.ltr,
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text('البادئة: ${contact.operatorPrefix}'),
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  String _scopeLabel(WorkshopScope scope) => switch (scope) {
        WorkshopScope.all => 'الكل',
        WorkshopScope.uncategorized => 'بدون تصنيف',
        WorkshopScope.importBatch => 'حسب دفعة',
        WorkshopScope.operatorPrefix => 'حسب البادئة',
        WorkshopScope.ftsSearch => 'بحث FTS5',
      };
}
