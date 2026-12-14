import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/app_providers.dart';
import '../../../core/identity/duplicate_intelligence_engine.dart';
import '../../../core/identity/soft_merge_repository.dart';
import '../../../core/ui/app_copy.dart';
import '../../../core/ui/ltr_text.dart';

class DuplicateIntelligencePage extends ConsumerStatefulWidget {
  const DuplicateIntelligencePage({super.key});

  @override
  ConsumerState<DuplicateIntelligencePage> createState() => _DuplicateIntelligencePageState();
}

class _DuplicateIntelligencePageState extends ConsumerState<DuplicateIntelligencePage> {
  String? _conflictingMergeId;
  String? _message;

  Future<void> _merge(
    DuplicateIntelligenceCandidate candidate,
    String survivorId,
  ) async {
    final absorbedId = survivorId == candidate.firstEntityId
        ? candidate.secondEntityId
        : candidate.firstEntityId;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('تأكيد الدمج'),
        content: const Text(
          'سيبقى السجل المختار ظاهراً ويُحتفظ بالسجل الآخر كرابط قابل للاستعادة. لن يُحذف أي سجل أو تاريخ.',
        ),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('دمج')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final repository = await ref.read(duplicateIntelligenceRepositoryProvider.future);
      await repository.merge(survivorId: survivorId, absorbedId: absorbedId);
      if (!mounted) return;
      setState(() => _message = 'تم الدمج بعد موافقتك؛ يمكنك التراجع من سجل الدمج أدناه.');
      ref.invalidate(duplicateReviewSnapshotProvider);
      ref.invalidate(contactsProvider);
      ref.invalidate(dashboardContactCountProvider);
      ref.invalidate(dashboardDecisionCountsProvider);
      ref.invalidate(dashboardRecentContactsProvider);
      ref.invalidate(archivedContactsProvider);
      ref.invalidate(timelineEventsProvider);
      setState(() {});
    } catch (_) {
      if (mounted) setState(() => _message = 'تعذّر إكمال العملية. حاول مرة أخرى.');
    }
  }

  Future<void> _undo(String mergeId) async {
    final repository = await ref.read(duplicateIntelligenceRepositoryProvider.future);
    try {
      await repository.undo(mergeId);
      if (!mounted) return;
      setState(() {
        _conflictingMergeId = null;
        _message = 'تم التراجع عن الدمج واستعادة الحالة السابقة.';
      });
      ref.invalidate(duplicateReviewSnapshotProvider);
      setState(() {});
    } on MergeUndoConflict {
      if (!mounted) return;
      setState(() {
        _conflictingMergeId = mergeId;
        _message = 'تعارض: عُدّل الشخص الباقي بعد الدمج. لم تُمس التعديلات؛ اختر الاستعادة الجزئية للسجل المدمج.';
      });
    } catch (_) {
      if (mounted) setState(() => _message = 'تعذّر إكمال العملية. حاول مرة أخرى.');
    }
  }

  Future<void> _restoreAbsorbedOnly(String mergeId) async {
    final repository = await ref.read(duplicateIntelligenceRepositoryProvider.future);
    try {
      await repository.restoreAbsorbedOnly(mergeId);
      if (!mounted) return;
      setState(() {
        _conflictingMergeId = null;
        _message = 'تمت استعادة السجل المدمج مع الحفاظ على تعديلات الشخص الباقي.';
      });
      ref.invalidate(duplicateReviewSnapshotProvider);
      ref.invalidate(contactsProvider);
      ref.invalidate(dashboardContactCountProvider);
      ref.invalidate(dashboardDecisionCountsProvider);
      ref.invalidate(dashboardRecentContactsProvider);
      setState(() {});
    } catch (_) {
      if (mounted) setState(() => _message = 'تعذّر إكمال العملية. حاول مرة أخرى.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = ref.watch(duplicateReviewSnapshotProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('مراجعة التكرارات والدمج الآمن')),
      body: snapshot.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(child: Text('تعذّر إكمال العملية. حاول مرة أخرى.')),
        data: (review) => Column(
          children: <Widget>[
            if (review.analysis.skippedBucketCount > 0)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  'تم تجاوز ${review.analysis.skippedBucketCount} مجموعات كبيرة لتفادي المقارنات التربيعية؛ راجع النتائج يدوياً.',
                  textAlign: TextAlign.center,
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(
                'مقارنات دقيقة: ${review.analysis.fineGrainedComparisons} • نتائج: ${review.analysis.candidates.length} • لا يحدث دمج تلقائي.',
              ),
            ),
            if (_message != null)
              Padding(padding: const EdgeInsets.all(10), child: Text(_message!)),
            Expanded(
              child: review.analysis.candidates.isEmpty
                  ? const Center(child: Text('لا توجد أزواج للمراجعة.'))
                  : ListView.separated(
                      padding: const EdgeInsets.all(12),
                      itemCount: review.analysis.candidates.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        final candidate = review.analysis.candidates[index];
                        final first = review.entities[candidate.firstEntityId]!;
                        final second = review.entities[candidate.secondEntityId]!;
                        return Card(
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              children: <Widget>[
                                Text(_tierLabel(candidate.tier), style: Theme.of(context).textTheme.labelLarge),
                                const SizedBox(height: 8),
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Expanded(child: _EntitySide(
                                      input: first,
                                      onKeep: () => _merge(candidate, first.id),
                                    )),
                                    const Padding(
                                      padding: EdgeInsets.symmetric(horizontal: 8, vertical: 20),
                                      child: Text('مقابل'),
                                    ),
                                    Expanded(child: _EntitySide(
                                      input: second,
                                      onKeep: () => _merge(candidate, second.id),
                                    )),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
            _MergeHistoryPanel(
              conflictId: _conflictingMergeId,
              onUndo: _undo,
              onRestoreAbsorbed: _restoreAbsorbedOnly,
            ),
          ],
        ),
      ),
    );
  }

  static String _tierLabel(DuplicateTier tier) => switch (tier) {
        DuplicateTier.tier1ExactPhone => 'المستوى الأول • رقم مطابق مؤكّد',
        DuplicateTier.tier2NameReview => 'المستوى الثاني • تشابه اسم للمراجعة فقط',
        DuplicateTier.tier3DataReview => 'المستوى الثالث • بيانات مشتركة للمراجعة',
        DuplicateTier.tier4Incomplete => 'المستوى الرابع • بيانات ناقصة / تحتاج متابعة',
      };
}

class _EntitySide extends StatelessWidget {
  final DuplicateCandidateInput input;
  final VoidCallback onKeep;

  const _EntitySide({required this.input, required this.onKeep});

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(input.displayName, style: Theme.of(context).textTheme.titleSmall),
          for (final phone in input.normalizedPhones)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: LtrText(phone),
            ),
          if (input.normalizedPhones.isEmpty) const Text('لا يوجد رقم مكتمل'),
          const SizedBox(height: 6),
          OutlinedButton(onPressed: onKeep, child: const Text('إبقاء هذا الشخص')),
        ],
      );
}

class _MergeHistoryPanel extends ConsumerWidget {
  final String? conflictId;
  final ValueChanged<String> onUndo;
  final ValueChanged<String> onRestoreAbsorbed;

  const _MergeHistoryPanel({
    required this.conflictId,
    required this.onUndo,
    required this.onRestoreAbsorbed,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return FutureBuilder<List<Map<String, Object?>>>(
      future: ref.read(duplicateIntelligenceRepositoryProvider.future).then((repo) => repo.activeMerges()),
      builder: (context, snapshot) {
        if (!snapshot.hasData || snapshot.data!.isEmpty) return const SizedBox.shrink();
        final merges = snapshot.data!;
        return SizedBox(
          height: 132,
          child: ListView(
            children: merges.map((merge) {
              final id = merge['merge_id'] as String;
              return ListTile(
                dense: true,
                title: Text('دمج قابل للتراجع • ${localArabicTime(merge['merged_at_utc'])}'),
                subtitle: Row(
                  children: <Widget>[
                    TextButton(onPressed: () => onUndo(id), child: const Text('تراجع كامل')),
                    if (conflictId == id)
                      TextButton(
                        onPressed: () => onRestoreAbsorbed(id),
                        child: const Text('استعادة جزئية مع حفظ التعديلات'),
                      ),
                  ],
                ),
              );
            }).toList(growable: false),
          ),
        );
      },
    );
  }
}
