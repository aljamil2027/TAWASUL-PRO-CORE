import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_providers.dart';
import '../core/backup/backup_coordinator.dart';
import '../core/backup/backup_passphrase.dart';

/// Override platform and staged-restore operations for host/widget tests.
class BackupRestoreActions {
  final Future<File?> Function() pickFile;
  final Future<void> Function(File file, String passphrase) stage;
  final Future<bool> Function() hasPending;
  final Future<void> Function() cancel;
  final Future<void> Function() exitApp;

  const BackupRestoreActions({
    required this.pickFile,
    required this.stage,
    required this.hasPending,
    required this.cancel,
    required this.exitApp,
  });
}

class SettingsBackupSection extends ConsumerStatefulWidget {
  final BackupExporter? exportBackup;
  final BackupRestoreActions? restoreActions;

  const SettingsBackupSection({this.exportBackup, this.restoreActions, super.key});

  @override
  ConsumerState<SettingsBackupSection> createState() =>
      _SettingsBackupSectionState();
}

class _SettingsBackupSectionState extends ConsumerState<SettingsBackupSection> {
  bool _busy = false;
  bool _pending = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadPending());
  }

  Future<void> _loadPending() async {
    try {
      final actions = widget.restoreActions;
      if (actions == null && !ref.read(encryptedDatabaseProvider.exists)) return;
      final pending = actions != null
          ? await actions.hasPending()
          : await hasPendingRestore(
              (await ref.read(encryptedDatabaseProvider.future)).databasePath,
            );
      if (mounted) setState(() => _pending = pending);
    } catch (_) {
      // The database may not be available in a standalone Settings preview.
    }
  }

  Future<File?> _pickBackup() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: <String>['sqlite', 'db'],
    );
    if (result == null || result.files.isEmpty) return null;
    final filePath = result.files.single.path;
    if (filePath == null) throw StateError('تعذّر قراءة الملف المحدد.');
    return File(filePath);
  }

  Future<void> _stage(File file, String passphrase) async {
    final actions = widget.restoreActions;
    if (actions != null) return actions.stage(file, passphrase);
    final database = await ref.read(encryptedDatabaseProvider.future);
    final service = await database.backupService();
    final coordinator = BackupCoordinator(
      service: service,
      activeDatabase: () => database.database,
      exportBackup: widget.exportBackup ?? _saveBackup,
    );
    await coordinator.stageEncryptedRestore(selectedFile: file, passphrase: passphrase);
  }

  Future<void> _restore() async {
    try {
      final file = await (widget.restoreActions?.pickFile ?? _pickBackup)();
      if (file == null || !mounted) return;
      var passphrase = '';
      var visible = false;
      final entered = await showDialog<String>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, updateDialog) => AlertDialog(
            title: const Text('كلمة مرور النسخة الاحتياطية'),
            content: TextField(
              obscureText: !visible,
              onChanged: (value) => passphrase = value,
              decoration: InputDecoration(
                labelText: 'كلمة المرور',
                suffixIcon: IconButton(
                  tooltip: visible ? 'إخفاء كلمة المرور' : 'إظهار كلمة المرور',
                  icon: Icon(visible ? Icons.visibility_off : Icons.visibility),
                  onPressed: () => updateDialog(() => visible = !visible),
                ),
              ),
            ),
            actions: <Widget>[
              TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('إلغاء')),
              FilledButton(onPressed: () => Navigator.pop(dialogContext, passphrase), child: const Text('متابعة')),
            ],
          ),
        ),
      );
      if (entered == null || !mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('تأكيد الاستعادة'),
          content: const Text('سيتم استبدال البيانات الحالية بهذه النسخة الاحتياطية عند إعادة تشغيل التطبيق. هل تريد المتابعة؟'),
          actions: <Widget>[
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('إلغاء')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('تأكيد')),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      setState(() => _busy = true);
      await _stage(file, entered);
      if (mounted) setState(() => _pending = true);
    } on BackupOperationException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message)));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تعذّر تجهيز النسخة المستعادة.')),
        );
      }
    } finally {
      if (mounted && _busy) setState(() => _busy = false);
    }
  }

  Future<void> _cancelPending() async {
    setState(() => _busy = true);
    try {
      final actions = widget.restoreActions;
      if (actions != null) {
        await actions.cancel();
      } else {
        final database = await ref.read(encryptedDatabaseProvider.future);
        await cancelPendingRestore(database.databasePath);
      }
      if (!mounted) return;
      setState(() => _pending = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم إلغاء الاستعادة المعلّقة.')),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تعذّر إلغاء الاستعادة المعلّقة.')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exitApp() async {
    final exit = widget.restoreActions?.exitApp;
    if (exit != null) {
      await exit();
    } else {
      await SystemNavigator.pop();
    }
  }

  Future<void> _saveBackup(File file) async {
    final result = await FilePicker.platform.saveFile(
      dialogTitle: 'حفظ النسخة الاحتياطية المشفرة',
      fileName: 'tawasul_backup.sqlite',
      bytes: await file.readAsBytes(),
    );
    if (result == null) throw StateError('أُلغي الحفظ.');
  }

  Future<void> _createBackup() async {
    final passphrase = TextEditingController();
    final confirmation = TextEditingController();
    var visible = false;
    String? error;
    final value = await showDialog<(String, String)>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, updateDialog) => AlertDialog(
          title: const Text('إنشاء نسخة احتياطية مشفرة'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const Text('هذه النسخة مشفرة بكلمة المرور هذه، ولا يمكن استرجاع البيانات إذا نُسيت.'),
                TextField(
                  controller: passphrase,
                  obscureText: !visible,
                  decoration: InputDecoration(
                    labelText: 'كلمة المرور',
                    suffixIcon: IconButton(
                      onPressed: () => updateDialog(() => visible = !visible),
                      icon: Icon(visible ? Icons.visibility_off : Icons.visibility),
                      tooltip: visible ? 'إخفاء كلمة المرور' : 'إظهار كلمة المرور',
                    ),
                  ),
                ),
                TextField(
                  controller: confirmation,
                  obscureText: !visible,
                  decoration: const InputDecoration(labelText: 'تأكيد كلمة المرور'),
                ),
                if (error != null) Text(error!),
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () {
                final message = validateBackupPassphrase(
                  passphrase.text,
                  confirmation.text,
                );
                if (message != null) {
                  updateDialog(() => error = message);
                  return;
                }
                Navigator.pop(dialogContext, (passphrase.text, confirmation.text));
              },
              child: const Text('إنشاء'),
            ),
          ],
        ),
      ),
    );
    passphrase.dispose();
    confirmation.dispose();
    if (value == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final database = await ref.read(encryptedDatabaseProvider.future);
      final service = await database.backupService();
      final coordinator = BackupCoordinator(
        service: service,
        activeDatabase: () => database.database,
        exportBackup: widget.exportBackup ?? _saveBackup,
      );
      await coordinator.createEncryptedBackup(
        passphrase: value.$1,
        confirmation: value.$2,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم حفظ النسخة الاحتياطية المشفرة.')),
      );
    } on BackupOperationException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.message)),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تعذّر إنشاء النسخة الاحتياطية أو حفظها.')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: Text('النسخ الاحتياطي المشفر والاستعادة',
                style: Theme.of(context).textTheme.titleMedium),
          ),
          ListTile(
            leading: const Icon(Icons.backup_outlined),
            title: const Text('إنشاء نسخة احتياطية مشفرة'),
            onTap: _busy ? null : _createBackup,
          ),
          ListTile(
            leading: const Icon(Icons.restore),
            title: const Text('استعادة من نسخة مشفرة'),
            onTap: _busy || _pending ? null : _restore,
          ),
          if (_busy) const LinearProgressIndicator(),
          if (_pending) ...<Widget>[
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: Text('تم تجهيز النسخة الاحتياطية للاستعادة بنجاح. أعد تشغيل التطبيق لإتمام الاستعادة.'),
            ),
            TextButton(onPressed: _busy ? null : _exitApp, child: const Text('إغلاق التطبيق لإتمام الاستعادة')),
            TextButton(onPressed: _busy ? null : _cancelPending, child: const Text('إلغاء الاستعادة المعلّقة')),
          ],
        ],
      ),
    );
  }
}
