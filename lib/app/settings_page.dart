import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_providers.dart';
import '../core/identity/identity_models.dart';
import '../core/theme/trust_visual.dart';
import '../core/ui/app_copy.dart';
import '../core/ui/ltr_text.dart';
import '../features/classification/presentation/classification_workshop_page.dart';
import '../features/import/presentation/import_page.dart';
import '../features/triage/presentation/number_triage_page.dart';

class SettingsPage extends ConsumerWidget {
  final bool encryptedHeader;
  final ValueChanged<Locale> onLanguageChanged;

  const SettingsPage({
    required this.encryptedHeader,
    required this.onLanguageChanged,
    super.key,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final arabic = isArabic(context);
    final countryCode = ref.watch(defaultCountryCodeProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr(context, 'الإعدادات والأمان', 'Settings & security')),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
        children: <Widget>[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text('دليل مؤشرات الثقة', style: Theme.of(context).textTheme.titleMedium),
                  const Text('ألوان ورموز الثقة ثابتة ولا تتغير بتصنيف جهة الاتصال.'),
                  Wrap(spacing: 6, children: <Widget>[
                    for (final level in TrustLevel.values)
                      if (level != TrustLevel.unknown) TrustChip(level: level),
                  ]),
                  const Text('غير محدد: بدون لون أو شارة.'),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    tr(context, 'اللغة', 'Language'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    initialValue: arabic ? 'ar' : 'en',
                    decoration: InputDecoration(
                      labelText: tr(context, 'لغة الواجهة', 'Interface language'),
                    ),
                    items: const <DropdownMenuItem<String>>[
                      DropdownMenuItem(value: 'ar', child: Text('العربية')),
                      DropdownMenuItem(value: 'en', child: Text('English')),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        onLanguageChanged(Locale(value));
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Column(
              children: <Widget>[
                ListTile(
                  leading: Icon(
                    encryptedHeader
                        ? Icons.verified_user_outlined
                        : Icons.warning_amber_outlined,
                    color: encryptedHeader
                        ? Theme.of(context).colorScheme.primary
                        : Theme.of(context).colorScheme.error,
                  ),
                  title: Text(tr(context, 'حالة الحماية', 'Protection status')),
                  subtitle: Text(
                    encryptedHeader
                        ? tr(context, 'مشفرة محلياً', 'Encrypted locally')
                        : tr(context, 'تحتاج إلى تحقق', 'Verification needed'),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.key_outlined),
                  title: Text(tr(context, 'مفتاح قاعدة البيانات', 'Database key')),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        tr(
                          context,
                          'يُدار عبر مخزن آمن مدعوم بـ',
                          'Managed through secure storage backed by',
                        ),
                      ),
                      const AndroidKeystoreLabel(),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Column(
              children: <Widget>[
                ListTile(
                  leading: const Icon(Icons.phone_in_talk_outlined),
                  title: Text(tr(context, 'رمز الدولة الافتراضي', 'Default country code')),
                  subtitle: countryCode.when(
                    loading: () => const LtrText('+967'),
                    error: (_, _) => const LtrText('+967'),
                    data: (value) => LtrText(value),
                  ),
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: () => _editCountryCode(
                    context,
                    ref,
                    countryCode.maybeWhen(data: (value) => value, orElse: () => '+967'),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.lock_outline),
                  title: Text(tr(context, 'قفل التطبيق', 'App lock')),
                  subtitle: Text(
                    tr(
                      context,
                      'القفل التلقائي والبصمة جزء من طبقة الحماية القادمة.',
                      'Auto-lock and biometrics are part of the upcoming protection layer.',
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Column(
              children: <Widget>[
                ListTile(
                  leading: const Icon(Icons.file_download_outlined),
                  title: const Text('استيراد وتنظيف'),
                  subtitle: const Text('هاتف، VCF، CSV، Excel مع معاينة وتراجع كامل'),
                  trailing: const Icon(Icons.arrow_back_ios_new, size: 18),
                  onTap: () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(builder: (_) => const ImportPage()),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.rule_folder_outlined),
                  title: const Text('مراجعة التكرارات'),
                  subtitle: const Text('لا يوجد دمج صامت بناءً على الاسم'),
                  trailing: const Icon(Icons.arrow_back_ios_new, size: 18),
                  onTap: () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(builder: (_) => const DuplicateReviewPage()),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.phone_missed_outlined),
                  title: const Text('مراجعة الاستيراد'),
                  subtitle: const Text('تصحيح الأرقام المعلّمة وترقيتها أو حذفها جماعياً'),
                  trailing: const Icon(Icons.arrow_back_ios_new, size: 18),
                  onTap: () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(builder: (_) => const NumberTriagePage()),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.label_outline),
                  title: const Text('ورشة التصنيف'),
                  subtitle: const Text('تصنيف جماعي حسب الدفعة أو البادئة أو البحث'),
                  trailing: const Icon(Icons.arrow_back_ios_new, size: 18),
                  onTap: () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(builder: (_) => const ClassificationWorkshopPage()),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              leading: const Icon(Icons.backup_outlined),
              title: Text(tr(context, 'النسخ الاحتياطي والاستعادة', 'Backup & restore')),
              subtitle: Text(
                tr(
                  context,
                  'ستستخدم نسخاً مشفرة قابلة للتحقق، وليست ملفات SQLite مكشوفة.',
                  'Uses verifiable encrypted backups, never exposed SQLite files.',
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            tr(context, 'تواصل برو — الإصدار 0.3.1', 'TAWASUL PRO — version 0.3.1'),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.labelMedium,
          ),
        ],
      ),
    );
  }

  Future<void> _editCountryCode(
    BuildContext context,
    WidgetRef ref,
    String current,
  ) async {
    final controller = TextEditingController(text: current);
    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(tr(context, 'رمز الدولة الافتراضي', 'Default country code')),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.phone,
          textDirection: TextDirection.ltr,
          decoration: const InputDecoration(hintText: '+967'),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(tr(context, 'إلغاء', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: Text(tr(context, 'حفظ', 'Save')),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null || !context.mounted) {
      return;
    }
    try {
      final repository = await ref.read(appSettingsRepositoryProvider.future);
      await repository.setDefaultCountryCode(value);
      ref.invalidate(defaultCountryCodeProvider);
      ref.invalidate(contactsRepositoryProvider);
      ref.invalidate(contactsProvider);
      ref.invalidate(dashboardContactCountProvider);
      ref.invalidate(dashboardRecentContactsProvider);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تعذّر إكمال العملية. حاول مرة أخرى.')),
        );
      }
    }
  }
}

class AndroidKeystoreLabel extends StatelessWidget {
  const AndroidKeystoreLabel({super.key});

  @override
  Widget build(BuildContext context) {
    return const Directionality(
      textDirection: TextDirection.ltr,
      child: Text('Android Keystore'),
    );
  }
}
