import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_providers.dart';
import '../core/backup/backup_coordinator.dart';
import '../core/backup/backup_passphrase.dart';

/// Backup creation UI. Restore is not exposed until database users can be
/// quiesced across the full replacement operation.
class SettingsBackupSection extends ConsumerStatefulWidget {
  final BackupExporter? exportBackup;

  const SettingsBackupSection({this.exportBackup, super.key});

  @override
  ConsumerState<SettingsBackupSection> createState() =>
      _SettingsBackupSectionState();
}

class _SettingsBackupSectionState extends ConsumerState<SettingsBackupSection> {
  bool _busy = false;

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
        ],
      ),
    );
  }
}
