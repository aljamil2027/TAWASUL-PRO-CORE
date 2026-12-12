import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/app_providers.dart';
import '../../../core/phone/phone_intelligence_engine.dart';
import '../../../core/ui/ltr_text.dart';
import '../domain/phone_sorting_models.dart';

class PhoneSortingCenterPage extends ConsumerStatefulWidget {
  const PhoneSortingCenterPage({super.key});

  @override
  ConsumerState<PhoneSortingCenterPage> createState() => _PhoneSortingCenterPageState();
}

class _PhoneSortingCenterPageState extends ConsumerState<PhoneSortingCenterPage> {
  PhoneSortingFilter _filter = PhoneSortingFilter.all;
  String? _message;

  Future<void> _refresh() async {
    ref.invalidate(phoneSortingCountsProvider);
    ref.invalidate(phoneSortingRowsProvider(_filter));
  }

  Future<void> _edit(PhoneSortingRecord record) async {
    final controller = TextEditingController(text: record.rawNumber);
    var overrideUssd = false;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, updateDialog) => AlertDialog(
          title: const Text('تصحيح الرقم'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TextField(
                controller: controller,
                keyboardType: TextInputType.phone,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(labelText: 'الرقم'),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('تأكيد أنه كود خدمة USSD'),
                value: overrideUssd,
                onChanged: (value) => updateDialog(() => overrideUssd = value ?? false),
              ),
            ],
          ),
          actions: <Widget>[
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('إلغاء')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('حفظ')),
          ],
        ),
      ),
    );
    if (accepted != true || !mounted) {
      controller.dispose();
      return;
    }
    try {
      final repository = await ref.read(phoneSortingRepositoryProvider.future);
      await repository.correctNumber(record.id, controller.text, ussdOverridden: overrideUssd);
      setState(() => _message = 'تم حفظ التصحيح دون تغيير سجل الرقم الأصلي قبل هذه المراجعة.');
      await _refresh();
    } catch (error) {
      setState(() => _message = error.toString());
    } finally {
      controller.dispose();
    }
  }

  Future<void> _changeType(PhoneSortingRecord record, String? value) async {
    if (value == null) return;
    try {
      final repository = await ref.read(phoneSortingRepositoryProvider.future);
      await repository.changeType(record.id, value);
      await _refresh();
    } catch (error) {
      if (mounted) setState(() => _message = error.toString());
    }
  }

  Future<void> _transfer(PhoneSortingRecord record) async {
    final repository = await ref.read(phoneSortingRepositoryProvider.future);
    final targets = await repository.transferTargets(record.entityId);
    if (!mounted || targets.isEmpty) {
      setState(() => _message = 'لا توجد جهة اتصال نشطة متاحة للنقل إليها.');
      return;
    }
    String? selectedId;
    final reasonController = TextEditingController(text: 'نقل من مركز فرز الأرقام بعد تأكيد المستخدم.');
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, updateDialog) => AlertDialog(
          title: const Text('نقل الرقم إلى شخص آخر'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              DropdownButtonFormField<String>(
                initialValue: selectedId,
                decoration: const InputDecoration(labelText: 'الشخص المستلم'),
                items: targets.map((target) => DropdownMenuItem<String>(
                  value: target.id,
                  child: Text(target.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
                )).toList(growable: false),
                onChanged: (value) => updateDialog(() => selectedId = value),
              ),
              TextField(controller: reasonController, decoration: const InputDecoration(labelText: 'سبب النقل')),
            ],
          ),
          actions: <Widget>[
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('إلغاء')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('نقل')),
          ],
        ),
      ),
    );
    if (accepted == true && selectedId != null && mounted) {
      try {
        await repository.transfer(
          phoneId: record.id,
          toEntityId: selectedId!,
          reason: reasonController.text,
        );
        setState(() => _message = 'تم النقل داخل معاملة واحدة مع حفظ سجل الملكية والهوية.');
        await _refresh();
      } catch (error) {
        setState(() => _message = error.toString());
      }
    }
    reasonController.dispose();
  }

  Future<void> _showHistory(PhoneSortingRecord record) async {
    final contacts = await ref.read(contactsRepositoryProvider.future);
    final history = await contacts.phoneIdentityHistoryForNumber(record.normalizedNumber);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('سجل هوية الرقم'),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              LtrText(record.rawNumber),
              const SizedBox(height: 8),
              if (history.isEmpty) const Text('لا توجد تغييرات هوية مسجلة.'),
              ...history.map((entry) => ListTile(
                dense: true,
                title: Text('${entry.previousOwnerName} ← ${entry.currentOwnerName}'),
                subtitle: Text('${entry.changedAt} • ${entry.reason}'),
              )),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('إغلاق')),
        ],
      ),
    );
  }

  Future<void> _archive(PhoneSortingRecord record) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('أرشفة الرقم؟'),
        content: const Text('سيبقى الرقم وسجل تغييره محفوظين؛ لن يتم حذف الصف.'),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('أرشفة')),
        ],
      ),
    );
    if (confirmed != true) return;
    final repository = await ref.read(phoneSortingRepositoryProvider.future);
    await repository.archive(record.id, note: 'أُرشف من مركز فرز الأرقام بعد تأكيد المستخدم.');
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final rows = ref.watch(phoneSortingRowsProvider(_filter));
    final counts = ref.watch(phoneSortingCountsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('مركز فرز الأرقام')),
      body: Column(
        children: <Widget>[
          counts.when(
            loading: () => const LinearProgressIndicator(),
            error: (error, _) => Text(error.toString()),
            data: (values) => SizedBox(
              height: 52,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                children: PhoneSortingFilter.values.map((filter) {
                  final count = values[filter] ?? 0;
                  return Padding(
                    padding: const EdgeInsetsDirectional.only(end: 6),
                    child: ChoiceChip(
                      label: Text('${filter.arabicLabel} ($count)'),
                      selected: _filter == filter,
                      onSelected: (_) => setState(() => _filter = filter),
                    ),
                  );
                }).toList(growable: false),
              ),
            ),
          ),
          if (_message != null)
            Padding(padding: const EdgeInsets.all(8), child: Text(_message!)),
          Expanded(
            child: rows.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => Center(child: Text(error.toString())),
              data: (values) => _filter == PhoneSortingFilter.unlinked
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          const Text('الأرقام غير المرتبطة موجودة في قائمة العناصر الواردة.'),
                          const SizedBox(height: 8),
                          FilledButton.icon(
                            onPressed: () => Navigator.of(context).maybePop(),
                            icon: const Icon(Icons.arrow_back),
                            label: const Text('العودة إلى قائمة الأرقام الواردة'),
                          ),
                        ],
                      ),
                    )
                  : values.isEmpty
                      ? const Center(child: Text('لا توجد أرقام في هذا الفلتر.'))
                      : ListView.separated(
                      itemCount: values.length,
                      padding: const EdgeInsets.all(12),
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, index) => _PhoneCard(
                        record: values[index],
                        onEdit: () => _edit(values[index]),
                        onTypeChanged: (value) => _changeType(values[index], value),
                        onArchive: () => _archive(values[index]),
                        onTransfer: () => _transfer(values[index]),
                        onHistory: () => _showHistory(values[index]),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PhoneCard extends StatelessWidget {
  final PhoneSortingRecord record;
  final VoidCallback onEdit;
  final ValueChanged<String?> onTypeChanged;
  final VoidCallback onArchive;
  final VoidCallback onTransfer;
  final VoidCallback onHistory;

  const _PhoneCard({
    required this.record,
    required this.onEdit,
    required this.onTypeChanged,
    required this.onArchive,
    required this.onTransfer,
    required this.onHistory,
  });

  @override
  Widget build(BuildContext context) {
    final syntaxLabel = switch (record.intelligence.syntaxClass) {
      PhoneSyntaxClass.ussdServiceCode => 'كود خدمة USSD',
      PhoneSyntaxClass.plausibleLocal => 'صالح بنيوياً - محلي',
      PhoneSyntaxClass.plausibleInternational => 'صالح بنيوياً - دولي',
      PhoneSyntaxClass.incomplete => 'غير مكتمل',
      PhoneSyntaxClass.invalidUnverifiable => 'غير صالح',
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(record.displayName, style: Theme.of(context).textTheme.titleMedium),
            LtrText(record.rawNumber, style: Theme.of(context).textTheme.bodyLarge),
            Wrap(spacing: 6, children: <Widget>[
              Chip(label: Text(syntaxLabel)),
              ...record.relations.map((flag) => Chip(
                    label: Text(flag == PhoneRelationFlag.sharedAcrossEntities
                        ? 'مشترك بين أشخاص'
                        : 'مكرر لنفس الشخص'),
                  )),
              if (record.intelligence.hints.isNotEmpty)
                Chip(label: Text('يحتاج مراجعة (${record.intelligence.hints.length})')),
            ]),
            Row(
              children: <Widget>[
                Expanded(
                  child: DropdownButtonFormField<String>(
                    initialValue: record.phoneType,
                    decoration: const InputDecoration(labelText: 'نوع الرقم'),
                    items: const <String>['personal', 'work', 'home', 'whatsapp', 'secondary', 'emergency', 'fax', 'unknown']
                        .map((type) => DropdownMenuItem(value: type, child: Text(type)))
                        .toList(growable: false),
                    onChanged: onTypeChanged,
                  ),
                ),
                IconButton(tooltip: 'تصحيح', onPressed: onEdit, icon: const Icon(Icons.edit_outlined)),
                IconButton(tooltip: 'سجل الرقم الكامل', onPressed: onHistory, icon: const Icon(Icons.history)),
                IconButton(tooltip: 'نقل إلى شخص آخر', onPressed: onTransfer, icon: const Icon(Icons.swap_horiz)),
                IconButton(tooltip: 'أرشفة دون حذف', onPressed: onArchive, icon: const Icon(Icons.archive_outlined)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
