import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/app_providers.dart';
import '../../../core/ui/ltr_text.dart';
import '../domain/triage_models.dart';
import 'phone_sorting_center_page.dart';

/// مراجعة الاستيراد — review, normalize, promote, or bulk-delete numbers
/// flagged during VCF, CSV, XLSX, and device-contact imports.
class NumberTriagePage extends ConsumerStatefulWidget {
  const NumberTriagePage({super.key});

  @override
  ConsumerState<NumberTriagePage> createState() => _NumberTriagePageState();
}

class _NumberTriagePageState extends ConsumerState<NumberTriagePage> {
  TriageIssueFilter _filter = TriageIssueFilter.all;
  final Set<String> _selectedIds = <String>{};
  final Map<String, String> _editedNumbers = <String, String>{};
  bool _busy = false;
  String? _message;

  void _setFilter(TriageIssueFilter filter) {
    if (_filter == filter) {
      return;
    }
    setState(() {
      _filter = filter;
      _selectedIds.clear();
      _message = null;
    });
  }

  Future<void> _choose(NumberTriageItem item, ServiceChoice choice) async {
    setState(() => _busy = true);
    try {
      final repository = await ref.read(numberTriageRepositoryProvider.future);
      await repository.chooseService(item.id, choice);
      if (!mounted) return;
      _selectedIds.remove(item.id);
      ref.invalidate(triageItemsProvider);
      ref.invalidate(dashboardDecisionCountsProvider);
    } catch (_) {
      if (mounted) setState(() => _message = 'تعذّر حفظ قرار الخدمة.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _promote(NumberTriageItem item) async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final repository = await ref.read(numberTriageRepositoryProvider.future);
      await repository.promote(
        item.id,
        editedRawNumber: _editedNumbers[item.id],
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _busy = false;
        _editedNumbers.remove(item.id);
        _selectedIds.remove(item.id);
        _message = 'تمت ترقية الرقم إلى جهة اتصال نشطة.';
      });
      ref.invalidate(triageItemsProvider(_filter));
      ref.invalidate(dashboardDecisionCountsProvider);
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _busy = false;
        _message = 'تعذّر إكمال العملية. حاول مرة أخرى.';
      });
    }
  }

  Future<void> _linkToExisting(NumberTriageItem item) async {
    final database = await ref.read(encryptedDatabaseProvider.future);
    final rows = (await database.database.rawQuery(
      "SELECT id, display_name FROM entities WHERE is_archived = 0 AND merged_into_entity_id IS NULL ORDER BY display_name COLLATE NOCASE LIMIT 500",
    )).cast<Map<String, Object?>>();
    if (rows.isEmpty || !mounted) {
      setState(() => _message = 'لا توجد جهات اتصال نشطة للربط.');
      return;
    }
    String? selectedId;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, updateDialog) => AlertDialog(
          title: const Text('ربط الرقم بشخص موجود'),
          content: DropdownButtonFormField<String>(
            initialValue: selectedId,
            decoration: const InputDecoration(labelText: 'الشخص'),
            items: rows.map((row) => DropdownMenuItem<String>(
              value: row['id'] as String,
              child: Text(row['display_name'] as String? ?? '', maxLines: 1, overflow: TextOverflow.ellipsis),
            )).toList(growable: false),
            onChanged: (value) => updateDialog(() => selectedId = value),
          ),
          actions: <Widget>[
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('إلغاء')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('ربط')),
          ],
        ),
      ),
    );
    if (accepted != true || selectedId == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final repository = await ref.read(numberTriageRepositoryProvider.future);
      await repository.linkToExisting(
        item.id,
        selectedId!,
        editedRawNumber: _editedNumbers[item.id],
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _selectedIds.remove(item.id);
        _editedNumbers.remove(item.id);
        _message = 'تم ربط الرقم بالشخص المحدد مع حفظ سجل الملكية والهوية.';
      });
      ref.invalidate(triageItemsProvider(_filter));
      ref.invalidate(dashboardDecisionCountsProvider);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _message = 'تعذّر إكمال العملية. حاول مرة أخرى.';
      });
    }
  }

  Future<void> _deleteSelected() async {
    if (_busy || _selectedIds.isEmpty) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('حذف الأرقام المحددة؟'),
        content: const Text('سيتم حذف العناصر غير الصالحة من قائمة الفرز فقط، مع بقاء جهات الاتصال النشطة دون تغيير.'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final repository = await ref.read(numberTriageRepositoryProvider.future);
      final count = await repository.deleteMany(_selectedIds.toList(growable: false));
      if (!mounted) {
        return;
      }
      setState(() {
        _busy = false;
        _selectedIds.clear();
        _message = 'تم حذف $count من الأرقام غير الصالحة.';
      });
      ref.invalidate(triageItemsProvider(_filter));
      ref.invalidate(dashboardDecisionCountsProvider);
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _busy = false;
        _message = 'تعذّر إكمال العملية. حاول مرة أخرى.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = ref.watch(triageItemsProvider(_filter));
    return Scaffold(
      appBar: AppBar(
        title: const Text('مراجعة الاستيراد'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const PhoneSortingCenterPage()),
            ),
            child: const Text('مركز فرز الأرقام'),
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                const Text('راجع الأرقام الناقصة وأكواد الخدمة قبل إضافتها إلى جهات الاتصال.'),
                const SizedBox(height: 10),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: TriageIssueFilter.values
                        .map(
                          (filter) => Padding(
                            padding: const EdgeInsetsDirectional.only(end: 6),
                            child: ChoiceChip(
                              label: Text(filter.arabicLabel),
                              selected: _filter == filter,
                              onSelected: (_) => _setFilter(filter),
                            ),
                          ),
                        )
                        .toList(growable: false),
                  ),
                ),
              ],
            ),
          ),
          if (_message != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(_message!, style: Theme.of(context).textTheme.bodySmall),
            ),
          Expanded(
            child: items.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => Center(child: Text('تعذّر إكمال العملية. حاول مرة أخرى.')),
              data: (values) {
                if (values.isEmpty) {
                  return const Center(child: Text('لا توجد أرقام معلّقة في هذا الفلتر.'));
                }
                return ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                  itemCount: values.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final item = values[index];
                    return _TriageCard(
                      item: item,
                      selected: _selectedIds.contains(item.id),
                      busy: _busy,
                      initialNumber: _editedNumbers[item.id] ?? item.rawNumber,
                      onSelected: (selected) {
                        setState(() {
                          if (selected == true) {
                            _selectedIds.add(item.id);
                          } else {
                            _selectedIds.remove(item.id);
                          }
                        });
                      },
                      onNumberChanged: (value) => _editedNumbers[item.id] = value,
                      onService: (choice) => _choose(item, choice),
                      onPromote: () => _promote(item),
                      onLink: () => _linkToExisting(item),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Row(
            children: <Widget>[
              Expanded(child: Text('المحدد: ${_selectedIds.length}')),
              FilledButton.icon(
                onPressed: _busy || _selectedIds.isEmpty ? null : _deleteSelected,
                icon: const Icon(Icons.delete_outline),
                label: const Text('حذف المحدد'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TriageCard extends StatelessWidget {
  final NumberTriageItem item;
  final bool selected;
  final bool busy;
  final String initialNumber;
  final ValueChanged<bool?> onSelected;
  final ValueChanged<String> onNumberChanged;
  final ValueChanged<ServiceChoice> onService;
  final VoidCallback onPromote;
  final VoidCallback onLink;

  const _TriageCard({
    required this.item,
    required this.selected,
    required this.busy,
    required this.initialNumber,
    required this.onSelected,
    required this.onNumberChanged,
    required this.onService,
    required this.onPromote,
    required this.onLink,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Checkbox(
                  key: ValueKey<String>('triage-select-${item.id}'),
                  value: selected,
                  onChanged: busy ? null : onSelected,
                ),
                Expanded(
                  child: Text(
                    item.displayName.isEmpty ? 'بدون اسم' : item.displayName,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                Chip(label: Text(item.issueLabel)),
              ],
            ),
            const SizedBox(height: 6),
            // Imported filenames (`جهات الاتصال.vcf`) render LTR so the
            // extension never flips to the front of the label.
            Wrap(
              spacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Text('المصدر:', style: Theme.of(context).textTheme.bodySmall),
                LtrText(
                  item.sourceLabel,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (item.issueType == TriageIssueType.serviceCode) ...[
              LtrText(item.rawNumber),
              Wrap(children: [
                for (final choice in ServiceChoice.values)
                  TextButton(onPressed: busy ? null : () => onService(choice), child: Text(switch (choice) {
                    ServiceChoice.kept => 'حفظ في أرقام الخدمات',
                    ServiceChoice.archived => 'أرشفة',
                    ServiceChoice.excluded => 'استبعاد',
                  })),
              ]),
            ] else ...[
            TextFormField(
              key: ValueKey<String>('triage-${item.id}'),
              initialValue: initialNumber,
              enabled: !busy,
              keyboardType: TextInputType.phone,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(
                labelText: 'الرقم بعد التصحيح',
                hintText: '+967 7xx xxx xxx',
                isDense: true,
              ),
              onChanged: onNumberChanged,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: <Widget>[
                OutlinedButton.icon(
                  key: ValueKey<String>('triage-promote-${item.id}'),
                  onPressed: busy ? null : onPromote,
                  icon: const Icon(Icons.person_add_alt_1_outlined),
                  label: const Text('ترقية'),
                ),
                OutlinedButton.icon(
                  onPressed: busy ? null : onLink,
                  icon: const Icon(Icons.link),
                  label: const Text('ربط بشخص موجود'),
                ),
              ],
            ),
            ],
          ],
        ),
      ),
    );
  }
}
