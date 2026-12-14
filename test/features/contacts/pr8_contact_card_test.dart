import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tawasul_pro/core/app_providers.dart';
import 'package:tawasul_pro/core/identity/identity_models.dart';
import 'package:tawasul_pro/core/theme/trust_visual.dart';
import 'package:tawasul_pro/features/classification/domain/classification_models.dart';
import 'package:tawasul_pro/features/classification/presentation/classification_workshop_page.dart';
import 'package:tawasul_pro/features/contacts/data/communication_launcher.dart';
import 'package:tawasul_pro/features/contacts/domain/communication_channels.dart';
import 'package:tawasul_pro/features/contacts/domain/contact.dart';
import 'package:tawasul_pro/features/contacts/presentation/contact_card.dart';
import 'package:tawasul_pro/features/contacts/presentation/contacts_page.dart';
import 'package:tawasul_pro/features/import/domain/import_models.dart';

class _UnavailableBridge implements CommunicationBridge {
  @override
  Future<bool> isAvailable(CommunicationChannel channel) async => false;
  @override
  Future<bool> open(CommunicationChannel channel, String uri) async => false;
}

double _contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return ((x > y ? x : y) + 0.05) / ((x < y ? x : y) + 0.05);
}

void main() {
  testWidgets('card trust, categories, channel contrast, accessible actions and RTL scaling', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final semantics = tester.ensureSemantics();
    for (final brightness in Brightness.values) {
      for (final channel in CommunicationChannel.values) {
        expect(_contrast(channelActiveIconColor(channel, brightness), channelCircleColor(channel, brightness)),
            greaterThanOrEqualTo(3), reason: 'active $brightness $channel');
        expect(_contrast(channelDisabledIconColor(brightness), channelDisabledSurfaceColor(brightness)),
            greaterThanOrEqualTo(3), reason: 'disabled $brightness $channel');
      }
    }
    var longPressed = 0;
    for (final level in TrustLevel.values) {
      final contact = Contact(id: 'one', displayName: '+201118847953', trustLevel: level,
        tagNames: const ['العمل', 'الأصدقاء', 'الأسرة'],
        phones: const [ContactPhone(label: '', number: '+201118847953', isPrimary: true)]);
      await tester.pumpWidget(ProviderScope(overrides: [
        defaultCountryCodeProvider.overrideWith((ref) async => '+967'),
        tagsProvider.overrideWith((ref) async => const <TagRecord>[]),
        communicationBridgeProvider.overrideWith((ref) => _UnavailableBridge()),
      ], child: MaterialApp(
        locale: const Locale('ar'), supportedLocales: const [Locale('ar')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: MediaQuery(data: const MediaQueryData(size: Size(360, 844), textScaler: TextScaler.linear(2)),
          child: Directionality(textDirection: TextDirection.rtl,
            child: Scaffold(body: SingleChildScrollView(child: ContactCard(
              contact: contact, onOpen: () {}, onLongPress: () => longPressed++,
            ))))),
      )));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull, reason: level.name);
      expect(find.byWidgetPredicate((widget) => widget is Text && widget.data == '+201118847953' &&
          widget.textDirection == TextDirection.ltr), findsWidgets);
      expect(find.text('+1'), findsOneWidget);
      expect(find.text(CommunicationUris.signalPrivacyHint), findsOneWidget);
      final visual = TrustVisual.forLevel(level);
      if (level == TrustLevel.unknown) {
        expect(find.byType(TrustChip), findsNothing);
        expect(find.byType(TrustEdge), findsNothing);
      } else {
        expect(find.text(visual.label), findsOneWidget);
        expect(find.byType(TrustEdge), findsOneWidget);
      }
      for (final channel in CommunicationChannel.values) {
        final finder = find.byWidgetPredicate((widget) => widget is Semantics && widget.properties.label == channel.label);
        expect(finder, findsOneWidget);
        final node = tester.widget<Semantics>(finder);
        expect(node.properties.button, isTrue);
        if (channel == CommunicationChannel.signal) {
          expect(node.properties.enabled, isTrue);
          expect(node.properties.hint, CommunicationUris.signalPrivacyHint);
        } else {
          expect(node.properties.enabled, isFalse);
        }
        expect(tester.getSize(finder).width, greaterThanOrEqualTo(48));
        expect(tester.getSize(finder).height, greaterThanOrEqualTo(48));
      }
    }
    await tester.longPress(find.text('+201118847953').first);
    await tester.pump(const Duration(milliseconds: 100));
    expect(longPressed, 1);
    final whatsapp = find.byWidgetPredicate((widget) => widget is Semantics && widget.properties.label == 'واتساب');
    expect(tester.widget<Semantics>(whatsapp).properties.enabled, isFalse);
    expect(tester.takeException(), isNull);
    // ignore: avoid_print
    print('PR8_TEST_PASS contact_card_and_a11y');
    semantics.dispose();
  });

  testWidgets('long press starts workshop with the contact selected', (tester) async {
    const contact = Contact(id: 'one', displayName: 'أحمد');
    const workshop = WorkshopContact(id: 'one', displayName: 'أحمد', primaryPhone: '',
      normalizedE164: '', operatorPrefix: '', tagNames: [], importBatchId: '');
    await tester.pumpWidget(ProviderScope(overrides: [
      contactsProvider('').overrideWith((ref) async => const [contact]),
      tagsProvider.overrideWith((ref) async => const <TagRecord>[]),
      defaultCountryCodeProvider.overrideWith((ref) async => '+967'),
      communicationBridgeProvider.overrideWith((ref) => _UnavailableBridge()),
      workshopContactsProvider(const WorkshopFilter()).overrideWith((ref) async => const [workshop]),
      importJobsProvider.overrideWith((ref) async => const <ImportJobRecord>[]),
      categoryCountsProvider.overrideWith((ref) async => const <String, int>{}),
      categoryAdoptionSummaryProvider.overrideWith((ref) async => null),
    ], child: const MaterialApp(home: ContactsPage())));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.longPress(find.text('أحمد'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(ClassificationWorkshopPage), findsOneWidget);
    final checkbox = find.byKey(const ValueKey<String>('workshop-contact-one'));
    expect(checkbox, findsOneWidget);
    expect(tester.widget<CheckboxListTile>(checkbox).value, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('zero and one category render without extra count', (tester) async {
    for (final names in <List<String>>[[], ['عمل']]) {
      await tester.pumpWidget(ProviderScope(overrides: [
        tagsProvider.overrideWith((ref) async => const <TagRecord>[]),
        defaultCountryCodeProvider.overrideWith((ref) async => '+967'),
        communicationBridgeProvider.overrideWith((ref) => _UnavailableBridge()),
      ], child: MaterialApp(home: Scaffold(body: ContactCard(
        contact: Contact(id: 'one', displayName: 'مريم', tagNames: names),
        onOpen: () {}, onLongPress: () {},
      )))));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('+1'), findsNothing);
      if (names.isNotEmpty) expect(find.text('عمل'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });
}
