import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/app_providers.dart';
import '../../../core/ui/app_copy.dart';
import '../../../core/ui/ltr_text.dart';
import '../../classification/presentation/classification_workshop_page.dart';
import '../../contacts/presentation/duplicate_intelligence_page.dart';
import '../../triage/presentation/number_triage_page.dart';
import '../data/app_settings_launcher.dart';
import '../data/device_contacts_importer.dart';
import '../data/import_parsers.dart';
import '../domain/import_models.dart';

enum _ImportFilter { all, newRecords, exactPhone, postImportReview, noPhone, incompletePhone, serviceCode }

class ImportPage extends ConsumerStatefulWidget {
  final DeviceContactsImporter deviceContacts;
  final ImportTimeouts timeouts;
  final ImportAnalysisWorker Function()? workerFactory;

  const ImportPage({
    super.key,
    this.deviceContacts = const DeviceContactsImporter(),
    this.timeouts = const ImportTimeouts(),
    this.workerFactory,
  });

  @override
  ConsumerState<ImportPage> createState() => _ImportPageState();
}

class _ImportPageState extends ConsumerState<ImportPage> {
  ImportAnalysisWorker? _worker;
  int _analysisGeneration = 0;
  ImportSourceType? _retrySource;
  ImportAnalysis? _analysis;
  String? _jobId;
  Set<String>? _pendingServiceIds;
  int _step = 0;
  bool _busy = false;
  ImportProgress? _progress;
  ImportJobRecord? _lastCommittedJob;
  String? _error;
  bool _permissionDenied = false;
  _ImportFilter _filter = _ImportFilter.all;

  bool _isCurrentAnalysis(int generation) => mounted && generation == _analysisGeneration;

  void _cancelAnalysis() {
    if (_step != 1) {
      return;
    }
    _analysisGeneration++;
    _worker?.cancel();
    _worker = null;
    setState(() {
      _busy = false;
      _step = 0;
      _progress = null;
      _analysis = null;
      _jobId = null;
      _pendingServiceIds = null;
      _error = null;
      _permissionDenied = false;
    });
  }

  @override
  void dispose() {
    _analysisGeneration++;
    _worker?.cancel();
    super.dispose();
  }

  Future<void> _chooseSource(ImportSourceType sourceType) async {
    if (_busy) {
      return;
    }
    final generation = ++_analysisGeneration;
    final worker = widget.workerFactory?.call() ?? ImportAnalysisWorker();
    _worker = worker;
    _retrySource = sourceType;
    setState(() {
      _busy = true;
      _analysis = null;
      _jobId = null;
      _pendingServiceIds = null;
      _error = null;
      _permissionDenied = false;
      _filter = _ImportFilter.all;
      _step = 1;
      _progress = const ImportProgress(processed: 0, total: 0, phase: 'جارٍ تجهيز المصدر');
    });
    try {
      // Permission must precede even opening the repository: database startup
      // and snapshot reads must never delay Android's READ_CONTACTS dialog.
      List<DeviceContactInput>? contacts;
      _PickedImportFile? file;
      if (sourceType == ImportSourceType.deviceContacts) {
        contacts = await _requestDeviceContactsPermission(generation);
        if (!_isCurrentAnalysis(generation)) {
          return;
        }
        if (contacts == null) {
          worker.cancel();
          _worker = null;
          setState(() {
            _busy = false;
            _step = 0;
            _progress = null;
            _error = _permissionDenied
                ? 'لم يتم منح صلاحية قراءة جهات الاتصال. لم يتم تغيير أي بيانات.'
                : null;
          });
          return;
        }
      } else {
        file = await _pickFile(sourceType);
        if (!_isCurrentAnalysis(generation)) {
          return;
        }
        if (file == null) {
          _cancelAnalysis();
          return;
        }
      }
      setState(() {
        _progress = const ImportProgress(
          processed: 0,
          total: 0,
          phase: 'جارٍ قراءة لقطة التكرارات المحلية',
        );
      });
      final repository = await ref
          .read(importRepositoryProvider.future)
          .timeout(widget.timeouts.snapshot);
      if (!_isCurrentAnalysis(generation)) {
        return;
      }
      final existing = await repository.duplicateSnapshot().timeout(widget.timeouts.snapshot);
      if (!_isCurrentAnalysis(generation)) {
        return;
      }
      void onProgress(ImportProgress progress) {
        if (_isCurrentAnalysis(generation)) {
          setState(() => _progress = progress);
        }
      }

      final Future<ImportAnalysis> analysisFuture;
      if (contacts != null) {
        analysisFuture = ImportEngine.analyzeDeviceContacts(
          sourceLabel: sourceType.arabicLabel,
          contacts: contacts,
          existing: existing,
          defaultCountryCode: repository.defaultCountryCode,
          worker: worker,
          onProgress: onProgress,
          timeout: widget.timeouts.analysis,
        );
      } else {
        analysisFuture = ImportEngine.analyzeBytes(
          sourceType: sourceType,
          sourceLabel: file!.name,
          bytes: file.bytes,
          existing: existing,
          defaultCountryCode: repository.defaultCountryCode,
          worker: worker,
          onProgress: onProgress,
          timeout: widget.timeouts.analysis,
        );
      }
      final parsed = await analysisFuture.timeout(widget.timeouts.analysis);
      if (!_isCurrentAnalysis(generation)) return;
      final analysis = (await repository.prepare(parsed, existing)).withRequiredContacts();
      if (!_isCurrentAnalysis(generation)) {
        return;
      }
      _worker = null;
      // The cancellable read-only phase is over. Remove its Cancel action
      // BEFORE beginning the existing atomic preview transaction. Cancellation
      // during contacts/snapshot/worker analysis can therefore write no rows.
      setState(() {
        _analysis = analysis;
        _step = 2;
        _progress = ImportProgress(
          processed: analysis.totalRows,
          total: analysis.totalRows,
          phase:
              'اكتمل التحليل محلياً خلال ${(analysis.elapsedMilliseconds / 1000).toStringAsFixed(1)} ثانية',
        );
      });
      final jobId = await repository.createPreviewJob(analysis);
      if (!_isCurrentAnalysis(generation)) {
        return;
      }
      Set<String>? pendingServiceIds;
      try {
        pendingServiceIds = await repository.pendingServiceCandidateIds(jobId);
      } catch (_) {
        // Keep the original accounting visible if the persisted review count
        // cannot be read; never guess the number of pending items.
      }
      if (!_isCurrentAnalysis(generation)) return;
      setState(() {
        _jobId = jobId;
        _pendingServiceIds = pendingServiceIds;
        _busy = false;
      });
      ref.invalidate(importJobsProvider);
      ref.invalidate(pendingDuplicateCountProvider);
      ref.invalidate(dashboardDecisionCountsProvider);
    } catch (error) {
      worker.cancel();
      if (!_isCurrentAnalysis(generation)) {
        return;
      }
      _worker = null;
      setState(() {
        _busy = false;
        _step = 0;
        _analysis = null;
        _jobId = null;
        _pendingServiceIds = null;
        _error = error is ImportAnalysisCancelled ? null : _friendlyError(error);
        _progress = null;
      });
    }
  }

  Future<List<DeviceContactInput>?> _requestDeviceContactsPermission(int generation) async {
    final proceed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('صلاحية جهات الاتصال'),
        content: const Text(
          'سيقرأ تواصل برو الأسماء وأرقام الهاتف من جهازك فقط لتحليلها محلياً. '
          'لن تُرسل البيانات إلى الإنترنت، ولن يتم إنشاء أي سجل قبل أن تراجع المعاينة وتضغط اعتماد الاستيراد.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('متابعة وطلب الصلاحية'),
          ),
        ],
      ),
    );
    if (proceed != true || !_isCurrentAnalysis(generation)) {
      return null;
    }
    setState(() {
      _progress = const ImportProgress(
        processed: 0,
        total: 0,
        phase: 'قراءة جهات اتصال الجهاز عبر القناة الأصلية',
      );
    });
    final contacts = await widget.deviceContacts.readContacts().timeout(widget.timeouts.contacts);
    if (_isCurrentAnalysis(generation) && contacts == null) {
      setState(() => _permissionDenied = true);
    }
    return contacts;
  }

  Future<_PickedImportFile?> _pickFile(ImportSourceType sourceType) async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: switch (sourceType) {
        ImportSourceType.vcf => <String>['vcf', 'vcard'],
        ImportSourceType.csv => <String>['csv', 'txt'],
        ImportSourceType.xlsx => <String>['xlsx'],
        ImportSourceType.deviceContacts => const <String>[],
      },
      withData: true,
    ).timeout(widget.timeouts.contacts);
    if (result == null || result.files.isEmpty) {
      return null;
    }
    final file = result.files.single;
    final bytes = file.bytes ?? (file.path == null ? null : await File(file.path!).readAsBytes().timeout(widget.timeouts.contacts));
    if (bytes == null || bytes.isEmpty) {
      throw StateError('تعذر قراءة الملف المحدد.');
    }
    return _PickedImportFile(name: file.name, bytes: bytes);
  }

  String _friendlyError(Object error) {
    if (error is TimeoutException) {
      return 'انتهت مهلة تجهيز الاستيراد. لم يتم تغيير أي بيانات. اضغط إعادة المحاولة.';
    }
    return 'تعذّر إكمال العملية. راجع سجل الاستيراد قبل إعادة المحاولة.';
  }

  Future<void> _openAppSettings() async {
    final opened = await AppSettingsLauncher.open();
    if (!mounted || opened) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'تعذر فتح إعدادات التطبيق تلقائياً. افتح إعدادات أندرويد ثم اسمح لجهات الاتصال يدوياً.',
        ),
      ),
    );
  }

  List<ImportCandidate> _filteredCandidates(ImportAnalysis analysis) {
    return analysis.candidates
        .where((candidate) {
          return switch (_filter) {
            _ImportFilter.all => true,
            _ImportFilter.newRecords => candidate.decision == ImportDecision.createNew,
            _ImportFilter.exactPhone => candidate.classification == ImportClassification.exactPhone,
            _ImportFilter.postImportReview => candidate.postImportReviewSuggested,
            _ImportFilter.incompletePhone =>
              candidate.classification == ImportClassification.incompletePhone,
            _ImportFilter.noPhone => candidate.classification == ImportClassification.noPhone,
            _ImportFilter.serviceCode =>
              candidate.classification == ImportClassification.serviceCode,
          };
        })
        .toList(growable: false);
  }

  void _setCandidateDecision(ImportCandidate candidate, ImportDecision decision) {
    final analysis = _analysis;
    if (analysis == null) {
      return;
    }
    setState(() {
      _analysis = analysis.withCandidate(candidate.copyWith(decision: decision));
    });
  }

  void _setFilter(_ImportFilter filter) {
    if (_filter == filter) {
      return;
    }
    setState(() => _filter = filter);
  }

  void _applyBulkDecision(ImportDecision decision, {required bool Function(ImportCandidate) predicate}) {
    final analysis = _analysis;
    if (analysis == null || _busy) {
      return;
    }
    final ids = analysis.candidates.where((c) => c.representedBy == null &&
        c.classification != ImportClassification.serviceCode && predicate(c)).map((candidate) => candidate.candidateId);
    setState(() => _analysis = analysis.withDecisions(ids, decision));
  }

  void _createAllVisible() {
    final analysis = _analysis;
    if (analysis == null) {
      return;
    }
    final visibleIds = _filteredCandidates(analysis).map((candidate) => candidate.candidateId).toSet();
    _applyBulkDecision(
      ImportDecision.createNew,
      predicate: (candidate) => visibleIds.contains(candidate.candidateId),
    );
  }

  void _mergeConfirmedPhones() {
    _applyBulkDecision(
      ImportDecision.merge,
      predicate: (candidate) => candidate.classification == ImportClassification.exactPhone &&
          candidate.primaryMatch?.existingEntityId != null,
    );
  }

  void _applyDuplicateStrategy(ImportDecision decision) {
    _applyBulkDecision(
      decision,
      predicate: (candidate) {
        final duplicate = candidate.classification == ImportClassification.exactPhone;
        if (!duplicate) {
          return false;
        }
        return decision == ImportDecision.skip || candidate.primaryMatch?.existingEntityId != null;
      },
    );
  }

  Future<void> _commit() async {
    final preview = _analysis;
    final jobId = _jobId;
    if (preview == null || jobId == null || !preview.hasActionableDecisions || _busy) {
      return;
    }
    final analysis = preview.commitPlan;
    setState(() {
      _analysis = analysis;
      _busy = true;
      _step = 2;
      _error = null;
      _progress = ImportProgress(
        processed: 0,
        total: analysis.totalRows,
        phase: 'بدء الإدراج الآمن',
      );
    });
    try {
      final repository = await ref.read(importRepositoryProvider.future);
      await repository.commit(
        jobId,
        analysis,
        onProgress: (progress) {
          if (mounted) {
            setState(() => _progress = progress);
          }
        },
      );
      if (!mounted) {
        return;
      }
      final committedJob = await repository.findJob(jobId);
      if (!mounted) {
        return;
      }
      setState(() {
        _busy = false;
        _step = 3;
        _progress = null;
        _lastCommittedJob = committedJob;
      });
      ref.invalidate(importJobsProvider);
      ref.invalidate(pendingDuplicateCountProvider);
      ref.invalidate(dashboardDecisionCountsProvider);
      ref.invalidate(contactsProvider);
      ref.invalidate(dashboardContactCountProvider);
      ref.invalidate(dashboardDecisionCountsProvider);
      ref.invalidate(dashboardRecentContactsProvider);
      ref.invalidate(archivedContactsProvider);
      ref.invalidate(timelineEventsProvider);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تم اعتماد الاستيراد محلياً.')));
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = _friendlyError(error);
        });
      }
    }
  }

  Future<void> _rollback(ImportJobRecord job) async {
    if (_busy) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('تراجع كامل عن الاستيراد؟'),
        content: const Text(
          'ستُحذف السجلات التي أنشأتها العملية وتُستعاد اللقطات السابقة للسجلات المدمجة. '
          'سيُسجل التراجع في الخط الزمني المحلي.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('تراجع كامل'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _progress = const ImportProgress(processed: 0, total: 1, phase: 'استعادة الحالة السابقة');
    });
    try {
      final repository = await ref.read(importRepositoryProvider.future);
      await repository.rollback(
        job.id,
        onProgress: (progress) {
          if (mounted) {
            setState(() => _progress = progress);
          }
        },
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _busy = false;
        _progress = null;
      });
      ref.invalidate(importJobsProvider);
      ref.invalidate(pendingDuplicateCountProvider);
      ref.invalidate(dashboardDecisionCountsProvider);
      ref.invalidate(contactsProvider);
      ref.invalidate(dashboardContactCountProvider);
      ref.invalidate(dashboardDecisionCountsProvider);
      ref.invalidate(dashboardRecentContactsProvider);
      ref.invalidate(archivedContactsProvider);
      ref.invalidate(timelineEventsProvider);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تم التراجع الكامل وتسجيل الحدث محلياً.')));
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
          _error = _friendlyError(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final analysis = _analysis;
    final visibleCandidates = analysis == null ? const <ImportCandidate>[] : _filteredCandidates(analysis);
    return Scaffold(
      appBar: AppBar(
        title: const Text('استيراد وتنظيف'),
        actions: <Widget>[
          IconButton(
            tooltip: 'مراجعة الاستيراد',
            onPressed: _busy
                ? null
                : () => Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(builder: (_) => const NumberTriagePage()),
                    ),
            icon: const Icon(Icons.phone_missed_outlined),
          ),
          IconButton(
            tooltip: 'ورشة التصنيف',
            onPressed: _busy
                ? null
                : () => Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(builder: (_) => const ClassificationWorkshopPage()),
                    ),
            icon: const Icon(Icons.label_outline),
          ),
          IconButton(
            tooltip: 'مراجعة التكرارات',
            onPressed: _busy
                ? null
                : () => Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(builder: (_) => const DuplicateReviewPage()),
                    ),
            icon: const Icon(Icons.rule_folder_outlined),
          ),
        ],
      ),
      bottomNavigationBar: _step == 2 && analysis != null
          ? _ImportCommitBar(
              analysis: analysis,
              pendingServiceIds: _pendingServiceIds,
              busy: _busy,
              onCommit: _commit,
            )
          : null,
      body: SafeArea(child: CustomScrollView(
        slivers: <Widget>[
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 16),
            sliver: SliverList(
              delegate: SliverChildListDelegate(<Widget>[
                _ImportStepper(currentStep: _step),
                if (_error != null) ...<Widget>[
                  const SizedBox(height: 12),
                  Card(
                    color: Theme.of(context).colorScheme.errorContainer,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          Text(_error!),
                          if (_step == 0 && _retrySource != null) ...<Widget>[
                            const SizedBox(height: 10),
                            OutlinedButton.icon(
                              key: const ValueKey<String>('import-analysis-retry'),
                              onPressed: _busy ? null : () => _chooseSource(_retrySource!),
                              icon: const Icon(Icons.refresh),
                              label: const Text('إعادة المحاولة'),
                            ),
                          ],
                          if (_permissionDenied) ...<Widget>[
                            const SizedBox(height: 10),
                            OutlinedButton.icon(
                              onPressed: _openAppSettings,
                              icon: const Icon(Icons.settings_outlined),
                              label: const Text('فتح إعدادات التطبيق'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                if (_step == 0) _SourceChooser(onChoose: _chooseSource),
                if (_step == 1) _ProgressCard(progress: _progress, busy: _busy, onCancel: _cancelAnalysis),
                if (_step == 2 && analysis != null) ...<Widget>[
                  _AnalysisSummary(analysis: analysis, progress: _progress),
                  const SizedBox(height: 12),
                  _AnalysisControls(
                    analysis: analysis,
                    filter: _filter,
                    onFilterChanged: _setFilter,
                    onCreateAllVisible: _createAllVisible,
                    onMergeConfirmedPhones: _mergeConfirmedPhones,
                    onSkipDuplicates: () => _applyDuplicateStrategy(ImportDecision.skip),
                    onMergeDuplicates: () => _applyDuplicateStrategy(ImportDecision.merge),
                    onOverwriteDuplicates: () => _applyDuplicateStrategy(ImportDecision.overwrite),
                  ),
                ],
                if (_step == 3) ...<Widget>[
                  _CommittedBanner(job: _lastCommittedJob),
                  if (_progress != null) ...<Widget>[
                    const SizedBox(height: 12),
                    _ProgressCard(progress: _progress, busy: _busy),
                  ],
                ],
              ]),
            ),
          ),
          if (_step == 2 && analysis != null)
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              sliver: SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, index) => Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _CandidateCard(
                      candidate: visibleCandidates[index],
                      onDecision: _setCandidateDecision,
                    ),
                  ),
                  childCount: visibleCandidates.length,
                ),
              ),
            ),
          if (_step == 3)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
              sliver: SliverList(
                delegate: SliverChildListDelegate(<Widget>[
                  const SizedBox(height: 8),
                  ImportHistorySection(onRollback: _rollback, busy: _busy),
                ]),
              ),
            ),
        ],
      )),
    );
  }
}

class _PickedImportFile {
  final String name;
  final List<int> bytes;

  const _PickedImportFile({required this.name, required this.bytes});
}

class _ImportStepper extends StatelessWidget {
  final int currentStep;

  const _ImportStepper({required this.currentStep});

  @override
  Widget build(BuildContext context) {
    final labels = <String>['المصدر', 'التحليل والتنظيف', 'المعاينة والاعتماد', 'السجل والتراجع'];
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
        child: Wrap(alignment: WrapAlignment.spaceEvenly, runSpacing: 10,
          children: labels.asMap().entries.map((entry) {
            final active = entry.key <= currentStep;
            return SizedBox(
              width: MediaQuery.textScalerOf(context).scale(68),
              child: Column(
                children: <Widget>[
                  CircleAvatar(
                    radius: 15,
                    backgroundColor: active ? Theme.of(context).colorScheme.primary : Colors.grey.shade300,
                    foregroundColor: active ? Theme.of(context).colorScheme.onPrimary : Colors.black54,
                    child: Text('${entry.key + 1}'),
                  ),
                  const SizedBox(height: 6),
                  Text(entry.value, textAlign: TextAlign.center, style: Theme.of(context).textTheme.labelSmall),
                ],
              ),
            );
          }).toList(growable: false),
        ),
      ),
    );
  }
}

class _SourceChooser extends StatelessWidget {
  final ValueChanged<ImportSourceType> onChoose;

  const _SourceChooser({required this.onChoose});

  @override
  Widget build(BuildContext context) {
    final sources = <({ImportSourceType type, IconData icon, String label, String detail})>[
      (type: ImportSourceType.deviceContacts, icon: Icons.contacts_outlined, label: 'جهات اتصال الهاتف', detail: 'قراءة محلية بعد شرح وطلب الصلاحية'),
      (type: ImportSourceType.vcf, icon: Icons.contact_page_outlined, label: 'ملف VCF', detail: 'vCard 2.1 / 3.0 / 4.0'),
      (type: ImportSourceType.csv, icon: Icons.table_chart_outlined, label: 'ملف CSV', detail: 'UTF-8 و BOM وفواصل متعددة'),
      (type: ImportSourceType.xlsx, icon: Icons.grid_on_outlined, label: 'ملف Excel', detail: 'قراءة الجدول الأول محلياً'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text('اختر مصدراً محلياً', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 6),
        const Text('لن يتغير أي سجل قبل شاشة المعاينة وقرارك الصريح.'),
        const SizedBox(height: 14),
        ...sources.map(
          (source) => Card(
            child: ListTile(
              leading: Icon(source.icon),
              title: Text(source.label),
              subtitle: Text(source.detail),
              trailing: const Icon(Icons.arrow_back_ios_new, size: 18),
              onTap: () => onChoose(source.type),
            ),
          ),
        ),
      ],
    );
  }
}

class _ProgressCard extends StatelessWidget {
  final ImportProgress? progress;
  final bool busy;

  final VoidCallback? onCancel;

  const _ProgressCard({required this.progress, required this.busy, this.onCancel});

  @override
  Widget build(BuildContext context) {
    final value = progress;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              value?.arabicPhase ?? 'جارٍ التحليل محلياً',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 14),
            LinearProgressIndicator(
              value: value == null || value.total == 0 ? null : value.fraction,
            ),
            const SizedBox(height: 10),
            if (value == null || value.total == 0)
              const Text('تحليل وتنظيف البيانات بعيداً عن واجهة المستخدم…')
            else
              LtrText('${_formatCount(value.processed)} / ${_formatCount(value.total)}'),
            if (busy) const SizedBox(height: 16),
            if (busy && onCancel != null) ...<Widget>[
              const Text('يمكنك إلغاء التحليل دون تغيير أي بيانات.'),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const ValueKey<String>('import-analysis-cancel'),
                onPressed: onCancel,
                icon: const Icon(Icons.close),
                label: const Text('إلغاء'),
              ),
            ] else if (busy)
              const Text('لا تغلق التطبيق أثناء تجهيز المعاينة.'),
          ],
        ),
      ),
    );
  }
}

String _formatCount(int value) =>
    value.toString().replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+(?!\d))'), (match) => '${match[1]},');

class _AnalysisSummary extends StatelessWidget {
  final ImportAnalysis analysis;
  final ImportProgress? progress;

  const _AnalysisSummary({required this.analysis, required this.progress});

  @override
  Widget build(BuildContext context) {
    return Card(
      color: Theme.of(context).colorScheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                const Text('معاينة '),
                Expanded(
                  child: LtrFilename(
                    analysis.sourceLabel,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'اكتمل التحليل محلياً خلال ${(analysis.elapsedMilliseconds / 1000).toStringAsFixed(1)} ثانية',
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: <Widget>[
                Chip(label: Text('جديد ${analysis.createCount}')),
                if (analysis.alreadyImported > 0) Chip(label: Text('مستورد مسبقاً ${analysis.alreadyImported}')),
                Chip(label: Text('تطابق برقم ${analysis.exactDuplicateCount}')),
                Chip(label: Text('مراجعة لاحقاً ${analysis.postImportReviewCount}')),
                Chip(label: Text('غير مكتمل ${analysis.incompletePhoneCount}')),
                Chip(label: Text('بدون رقم ${analysis.noPhoneCount}')),
                Chip(label: Text('أكواد خدمة ${analysis.serviceCodeCount}')),
              ],
            ),
            const SizedBox(height: 8),
            Text('تفصيل ما قبل الاستيراد', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 6),
            _BreakdownChips(breakdown: analysis.commitPlan.breakdown),
            if (progress != null && progress!.total > 0) ...<Widget>[
              const SizedBox(height: 10),
              LinearProgressIndicator(value: progress!.fraction),
            ],
          ],
        ),
      ),
    );
  }
}

class _AnalysisControls extends StatelessWidget {
  final ImportAnalysis analysis;
  final _ImportFilter filter;
  final ValueChanged<_ImportFilter> onFilterChanged;
  final VoidCallback onCreateAllVisible;
  final VoidCallback onMergeConfirmedPhones;
  final VoidCallback onSkipDuplicates;
  final VoidCallback onMergeDuplicates;
  final VoidCallback onOverwriteDuplicates;

  const _AnalysisControls({
    required this.analysis,
    required this.filter,
    required this.onFilterChanged,
    required this.onCreateAllVisible,
    required this.onMergeConfirmedPhones,
    required this.onSkipDuplicates,
    required this.onMergeDuplicates,
    required this.onOverwriteDuplicates,
  });

  @override
  Widget build(BuildContext context) {
    final filters = <(_ImportFilter filter, String label, int count)>[
      (_ImportFilter.all, 'الكل', analysis.totalRows),
      (_ImportFilter.newRecords, 'جديد', analysis.createCount),
      (_ImportFilter.exactPhone, 'تطابق برقم', analysis.exactDuplicateCount),
      (_ImportFilter.postImportReview, 'مراجعة لاحقاً', analysis.postImportReviewCount),
      (
        _ImportFilter.incompletePhone,
        'غير مكتمل',
        analysis.incompletePhoneCount,
      ),
      (_ImportFilter.noPhone, 'بدون رقم', analysis.noPhoneCount),
      (_ImportFilter.serviceCode, 'أكواد خدمة', analysis.serviceCodeCount),
    ];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text('تصفية المعاينة', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: filters
                    .map(
                      (item) => Padding(
                        padding: const EdgeInsetsDirectional.only(end: 6),
                        child: ChoiceChip(
                          label: Text('${item.$2} ${item.$3}'),
                          selected: filter == item.$1,
                          onSelected: (_) => onFilterChanged(item.$1),
                        ),
                      ),
                    )
                    .toList(growable: false),
              ),
            ),
            const Divider(height: 20),
            Text('قرارات جماعية للفئة المختارة', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                OutlinedButton.icon(
                  onPressed: analysis.totalRows == 0 ? null : onCreateAllVisible,
                  icon: const Icon(Icons.person_add_alt_1_outlined),
                  label: const Text('إنشاء كل الظاهر كجديد'),
                ),
                OutlinedButton.icon(
                  onPressed: analysis.exactDuplicateCount == 0 ? null : onMergeConfirmedPhones,
                  icon: const Icon(Icons.merge_type_outlined),
                  label: const Text('دمج التطابقات الرقمية'),
                ),
                OutlinedButton.icon(
                  onPressed: analysis.duplicateCount == 0 ? null : onSkipDuplicates,
                  icon: const Icon(Icons.skip_next_outlined),
                  label: const Text('تخطي التكرارات'),
                ),
                OutlinedButton.icon(
                  onPressed: analysis.duplicateCount == 0 ? null : onMergeDuplicates,
                  icon: const Icon(Icons.merge_type_outlined),
                  label: const Text('دمج التكرارات'),
                ),
                OutlinedButton.icon(
                  onPressed: analysis.duplicateCount == 0 ? null : onOverwriteDuplicates,
                  icon: const Icon(Icons.swap_horiz_outlined),
                  label: const Text('استبدال التكرارات'),
                ),
              ],
            ),
            if (analysis.hasUnresolvedReview) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                'ستُتخطى ${analysis.reviewCount} مطابقة هاتفية غير محسومة عند الاعتماد؛ الدمج أو الاستبدال اختياري.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ImportCommitBar extends StatelessWidget {
  final ImportAnalysis analysis;
  final bool busy;
  final VoidCallback onCommit;
  final Set<String>? pendingServiceIds;

  const _ImportCommitBar({required this.analysis, required this.pendingServiceIds, required this.busy, required this.onCommit});

  @override
  Widget build(BuildContext context) {
    final canCommit = !busy && analysis.hasActionableDecisions;
    final plan = analysis.commitPlan;
    final pending = pendingServiceIds;
    final review = pending == null ? null : plan.candidates.where((item) =>
      item.decision == ImportDecision.skip && pending.contains(item.candidateId)).length;
    final summary = review == null ? plan.breakdown.summary :
        'جديد ${plan.createCount} • تخطي ${plan.skipCount - review} • للمراجعة $review'
        '${plan.mergeCount > 0 ? ' • دمج ${plan.mergeCount}' : ''}'
        '${plan.overwriteCount > 0 ? ' • استبدال ${plan.overwriteCount}' : ''}';
    return Material(
      elevation: 10,
      color: Theme.of(context).colorScheme.surface,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  summary,
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ),
              FilledButton.icon(
                key: const ValueKey<String>('import-commit'),
                onPressed: canCommit ? onCommit : null,
                icon: busy
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.check_circle_outline),
                label: const Text('اعتماد الاستيراد'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CandidateCard extends StatelessWidget {
  final ImportCandidate candidate;
  final void Function(ImportCandidate candidate, ImportDecision decision) onDecision;

  const _CandidateCard({required this.candidate, required this.onDecision});

  @override
  Widget build(BuildContext context) {
    final match = candidate.primaryMatch;
    final canMerge =
        match?.existingEntityId != null && match?.reason == DuplicateMatchReason.exactE164;
    final needsReview = candidate.decision == ImportDecision.review;
    final initialDecision =
        !canMerge &&
            (candidate.decision == ImportDecision.merge ||
                candidate.decision == ImportDecision.overwrite)
        ? ImportDecision.review
        : candidate.decision;
    final items = <DropdownMenuItem<ImportDecision>>[
      const DropdownMenuItem(
        value: ImportDecision.review,
        child: Text('مراجعة لاحقاً (تخطي عند الاعتماد)'),
      ),
      const DropdownMenuItem(value: ImportDecision.createNew, child: Text('إنشاء سجل جديد')),
      if (canMerge)
        const DropdownMenuItem(value: ImportDecision.merge, child: Text('دمج مع السجل الموجود')),
      if (canMerge)
        const DropdownMenuItem(
          value: ImportDecision.overwrite,
          child: Text('استبدال السجل الموجود'),
        ),
      const DropdownMenuItem(value: ImportDecision.skip, child: Text('تخطي')),
    ];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    candidate.row.displayName.isEmpty ? 'بدون اسم' : candidate.row.displayName,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                _classificationChip(context, candidate.classification),
              ],
            ),
            if (candidate.row.organization.isNotEmpty) Text(candidate.row.organization),
            if (candidate.row.phones.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text('بدون رقم هاتف'),
              ),
            ...candidate.row.phones.map(
              (phone) => Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: Text(phone.rawNumber),
                    ),
                    if (phone.isServiceCode)
                      Text(
                        'كود خدمة / USSD — يُقترح تخطيه ويمكن تغييره.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    if (phone.isIncomplete)
                      Text(
                        'رقم غير مكتمل: ${phone.incompleteReason ?? 'تعذر تطبيع الرقم'}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                  ],
                ),
              ),
            ),
            if (match != null) ...<Widget>[
              const Divider(),
              Text(match.isIntraFile ? 'تكرار داخل الملف: ${match.existingDisplayName}' : 'السجل الموجود: ${match.existingDisplayName}'),
              if (match.matchingE164 != null)
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: Text('الرقم المطابق: ${match.matchingE164}'),
                ),
              if (match.isIntraFile)
                Text(
                  'هذا تطابق هاتفي داخل الملف؛ سيُتخطى عند الاعتماد ما لم تختر إنشاءه صراحةً.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
            ],
            const SizedBox(height: 8),
            if (candidate.representedBy != null)
              const Text('مستورد مسبقاً')
            else if (!candidate.requiredContact && candidate.classification != ImportClassification.serviceCode)
              DropdownButtonFormField<ImportDecision>(
              initialValue: initialDecision,
              decoration: InputDecoration(
                labelText: needsReview ? 'مطابقة هاتفية — الدمج اختياري' : 'الإجراء المقترح',
              ),
              items: items,
              onChanged: (decision) {
                if (decision != null) {
                  onDecision(candidate, decision);
                }
              },
            ),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(candidate.representedBy == null ? _decisionHint() : '', style: Theme.of(context).textTheme.bodySmall),
            ),
          ],
        ),
      ),
    );
  }

  String _decisionHint() {
    if (candidate.classification == ImportClassification.newRecord &&
        candidate.postImportReviewSuggested) {
      return 'تشابه الأسماء أو بلوغ حد الفحص معلومة غير مانعة؛ سيُنشأ سجل جديد. '
          'يمكنك فتح مراجعة التكرارات بعد الاستيراد.';
    }
    return switch (candidate.classification) {
      ImportClassification.newRecord =>
        'لا يوجد تطابق هاتفي؛ سيُنشأ سجل جديد إذا أبقيت القرار المقترح.',
      ImportClassification.exactPhone || ImportClassification.possibleDuplicate =>
        candidate.primaryMatch?.existingEntityId == null
            ? 'تطابق هاتفي داخل الملف؛ سيُتخطى عند الاعتماد إن بقي للمراجعة، ولا يوجد دمج مع سجل قائم.'
            : 'تطابق هاتفي مع سجل قائم؛ اختر الدمج أو الاستبدال صراحةً، وإلا سيُتخطى عند الاعتماد.',
      ImportClassification.serviceCode =>
        'سيبقى كود الخدمة في مراجعة الاستيراد ولن يُضاف كجهة اتصال.',
      ImportClassification.noPhone =>
        'سيُحفظ كجهة اتصال بدون رقم.',
      ImportClassification.incompletePhone =>
        'سيُحفظ الرقم كما هو للمراجعة في مركز فرز الأرقام.',
    };
  }

  Widget _classificationChip(BuildContext context, ImportClassification classification) {
    final label = switch (classification) {
      ImportClassification.newRecord => 'جديد',
      ImportClassification.exactPhone => 'تطابق رقم مؤكد',
      ImportClassification.possibleDuplicate => 'تطابق محتمل',
      ImportClassification.incompletePhone => 'رقم غير مكتمل',
      ImportClassification.noPhone => 'بدون رقم',
      ImportClassification.serviceCode => 'كود خدمة',
    };
    return Chip(label: Text(label));
  }
}

class _CommittedBanner extends StatelessWidget {
  final ImportJobRecord? job;

  const _CommittedBanner({required this.job});

  @override
  Widget build(BuildContext context) {
    final committedJob = job;
    return Card(
      color: Theme.of(context).colorScheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.verified_outlined),
              title: Text('تم اعتماد الاستيراد'),
              subtitle: Text('يمكنك مراجعة العملية أو تنفيذ تراجع كامل من سجل العمليات.'),
            ),
            if (committedJob != null) ...<Widget>[
              const Divider(),
              Text('تفصيل ما بعد الاستيراد', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 6),
              _BreakdownChips(breakdown: committedJob.breakdown),
            ],
          ],
        ),
      ),
    );
  }
}

class _BreakdownChips extends StatelessWidget {
  final ImportBreakdown breakdown;

  const _BreakdownChips({required this.breakdown});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(breakdown.summary),
        Text('من المتخطّى: تكرار ${breakdown.duplicatesSkipped}'),
        const Text('المعلّم يشمل جهات محفوظة وأكواد خدمة، وليس عدداً إضافياً.'),
      ],
    );
  }
}

/// Import history list. Public so widget tests can assert that imported
/// filenames render with an explicit LTR direction in the RTL app.
class ImportHistorySection extends ConsumerWidget {
  final Future<void> Function(ImportJobRecord job) onRollback;
  final bool busy;

  const ImportHistorySection({
    required this.onRollback,
    required this.busy,
    super.key,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final jobs = ref.watch(importJobsProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text('سجل عمليات الاستيراد', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        jobs.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (error, _) => Text('تعذّر إكمال العملية. حاول مرة أخرى.'),
          data: (items) {
            if (items.isEmpty) {
              return const Text('لا توجد عمليات بعد.');
            }
            return Column(
              children: items
                  .map(
                    (job) => Card(
                      child: ListTile(
                        leading: const Icon(Icons.history),
                        // Filenames such as `جهات الاتصال.vcf` must not invert
                        // their extension in the RTL history list.
                        title: LtrFilename(job.sourceLabel),
                        subtitle: Text('${arabicKey(job.status.wireValue)} • ${job.totalRows} صف • جديد ${job.insertedCount} • دمج ${job.mergedCount} • تخطي ${job.skippedCount}'),
                        trailing: job.status == ImportJobStatus.committed
                            ? TextButton(
                                onPressed: busy ? null : () => onRollback(job),
                                child: const Text('تراجع'),
                              )
                            : null,
                      ),
                    ),
                  )
                  .toList(growable: false),
            );
          },
        ),
      ],
    );
  }
}

class DuplicateReviewPage extends StatelessWidget {
  const DuplicateReviewPage({super.key});

  @override
  Widget build(BuildContext context) => const DuplicateIntelligencePage();
}
