import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tawasul_pro/app/settings_page.dart';
import 'package:tawasul_pro/core/app_providers.dart';
import 'package:tawasul_pro/core/identity/identity_models.dart';
import 'package:tawasul_pro/core/theme/app_tokens.dart';
import 'package:tawasul_pro/core/theme/category_palette.dart';
import 'package:tawasul_pro/core/theme/trust_visual.dart';
import 'package:tawasul_pro/core/ui/app_copy.dart';
import 'package:tawasul_pro/core/ui/contact_initial.dart';

double contrast(Color a, Color b) {
  final aL = a.computeLuminance();
  final bL = b.computeLuminance();
  return ((aL > bL ? aL : bL) + 0.05) / ((aL < bL ? aL : bL) + 0.05);
}

void main() {
  test('text and trust indicator contrast in light and dark surfaces', () {
    for (final brightness in Brightness.values) {
      final dark = brightness == Brightness.dark;
      final theme = AppTokens.theme(brightness);
      final surface = theme.colorScheme.surface;
      expect(contrast(theme.colorScheme.onSurface, surface), greaterThanOrEqualTo(4.5));
      expect(contrast(theme.colorScheme.onPrimary, theme.colorScheme.primary), greaterThanOrEqualTo(4.5));
      expect(contrast(dark ? AppTokens.darkMuted : AppTokens.muted,
          dark ? AppTokens.darkBackground : AppTokens.background), greaterThanOrEqualTo(4.5));
      for (final level in TrustLevel.values.where((value) => value != TrustLevel.unknown)) {
        final color = TrustVisual.forLevel(level).color(brightness)!;
        expect(contrast(color, surface), greaterThanOrEqualTo(4.5), reason: '$brightness $level text and icons');
        expect(contrast(color, dark ? AppTokens.darkBackground : AppTokens.background), greaterThanOrEqualTo(3), reason: '$brightness $level edge');
      }
    }
    // ignore: avoid_print
    print('PR8_TEST_PASS tokens_contrast');
  });

  testWidgets('eight trust states, category palette and Settings legend', (tester) async {
    for (final level in TrustLevel.values) {
      final visual = TrustVisual.forLevel(level);
      if (level == TrustLevel.unknown) {
        expect(visual.icon, isNull);
        expect(visual.lightColor, isNull);
        expect(visual.darkColor, isNull);
      } else {
        expect(visual.label, isNotEmpty);
        expect(visual.icon, isNotNull);
      }
    }
    final legacy = CategoryPalette.resolve('family', storedHex: '#0D7A6F');
    expect(legacy.color, CategoryPalette.resolve('family').color);
    expect(CategoryPalette.resolve('family', storedHex: '#2455A4').color, const Color(0xFF2455A4));
    expect(CategoryPalette.resolve('family', storedHex: '#FF0000').color, legacy.color);
    expect(CategoryPalette.colors, hasLength(9));
    await tester.pumpWidget(ProviderScope(overrides: [
      defaultCountryCodeProvider.overrideWith((ref) async => '+967'),
    ], child: MaterialApp(
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: SettingsPage(encryptedHeader: true, onLanguageChanged: (_) {}),
    )));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.scrollUntilVisible(find.text('دليل مؤشرات الثقة'), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('دليل مؤشرات الثقة'), findsOneWidget);
    expect(find.text('موثوق جداً'), findsOneWidget);
    expect(find.text('احتيال محتمل'), findsOneWidget);
    expect(tester.takeException(), isNull);
    // ignore: avoid_print
    print('PR8_TEST_PASS trust_and_categories');
  });

  test('honorific initials preserve source letters and numbers are Western', () {
    expect(contactInitial('الدكتورة مريم'), 'م');
    expect(contactInitial('الدكتور أحمد'), 'أ');
    expect(contactInitial('الأستاذة إيمان'), 'إ');
    expect(contactInitial('د. م. أحمد'), 'أ');
    expect(contactInitial('الدكتور'), 'ا');
    expect(contactInitial('المعتصم بالله'), 'م');
    expect(contactInitial('العائلة'), 'ع');
    // ignore: avoid_print
    print('PR9_TEST_PASS avatar_article_initials');
    expect(contactInitial('+967777123456'), isNull);
    expect(contactInitial(''), isNull);
    expect(arabicDigits('٠١٢٣٤٥٦٧٨٩ ۰۱۲۳۴۵۶۷۸۹'), '0123456789 0123456789');
    expect(bulkNumber(4280), '4,280');
    // ignore: avoid_print
    print('PR8_TEST_PASS avatar_and_western_digits');
  });
}
