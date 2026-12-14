import '../../../core/identity/identity_models.dart';
import '../../../core/phone/phone_intelligence_engine.dart';
import '../../../core/phone/phone_number_normalizer.dart' as phone_normalizer;
import 'contact.dart';

/// Only a successful external launch is an event. It is not a sent message.
enum CommunicationChannel { call, whatsapp, sms, telegram, signal }

extension CommunicationChannelCopy on CommunicationChannel {
  String get label => switch (this) {
    CommunicationChannel.call => 'اتصال',
    CommunicationChannel.whatsapp => 'واتساب',
    CommunicationChannel.sms => 'رسالة نصية',
    CommunicationChannel.telegram => 'تيليجرام',
    CommunicationChannel.signal => 'سيجنال',
  };

  String get openedTitle => switch (this) {
    CommunicationChannel.call => 'فُتح تطبيق الاتصال',
    CommunicationChannel.whatsapp => 'فُتح واتساب',
    CommunicationChannel.sms => 'فُتح تطبيق الرسائل',
    CommunicationChannel.telegram => 'فُتح تيليجرام',
    CommunicationChannel.signal => 'فُتح سيجنال',
  };
}

/// Pure URI selection. Does not open an application or modify stored values.
abstract final class CommunicationUris {
  static const missingPhoneReason = 'يتطلب رقماً أساسياً صالحاً ونشطاً.';
  static const missingSignalReason = 'يتطلب رقماً صالحاً أو رابط سيجنال محفوظاً.';
  static const signalPrivacyHint = 'قد لا يعمل إذا أخفى الشخص رقمه في سيجنال.';
  static const launchDescription = 'فتح قناة التواصل بطلب المستخدم.';

  /// Accept only explicitly saved links to Signal's exact HTTPS host.
  /// Phone-derived fragments are rejected. The input is never rewritten.
  static String? savedSignalUsernameUrl(String value) {
    if (value != value.trim() ||
        !RegExp(r'^https://signal\.me(?:/|#|\?)', caseSensitive: false).hasMatch(value)) {
      return null;
    }
    final parsed = Uri.tryParse(value);
    if (parsed == null || parsed.scheme != 'https' || parsed.host != 'signal.me' ||
        parsed.userInfo.isNotEmpty || parsed.authority.toLowerCase() != 'signal.me' ||
        (parsed.path.replaceAll('/', '').isEmpty && parsed.fragment.isEmpty) ||
        RegExp(r'^p/', caseSensitive: false).hasMatch(parsed.fragment)) {
      return null;
    }
    return value;
  }

  static ContactPhone? activePrimary(Contact contact, {String defaultCountryCode = '+967'}) {
    for (final phone in contact.phones) {
      if (!phone.isPrimary || !phone.isActive || phone.status != PhoneStatus.active) continue;
      final classification = PhoneIntelligenceEngine(defaultCountryCode: defaultCountryCode).classify(phone.number);
      if (classification.plausible) return phone;
    }
    return null;
  }

  static Uri? build(CommunicationChannel channel, Contact contact, {String defaultCountryCode = '+967'}) {
    if (channel == CommunicationChannel.signal) {
      final saved = savedSignalUsernameUrl(contact.website);
      if (saved != null) return Uri.parse(saved);
    }
    final phone = activePrimary(contact, defaultCountryCode: defaultCountryCode);
    if (phone == null) return null;
    final normalized = phone_normalizer.normalizePhoneNumber(phone.number, defaultCountryCode: defaultCountryCode);
    if (!RegExp(r'^\+[1-9][0-9]{7,14}$').hasMatch(normalized)) return null;
    if (channel == CommunicationChannel.signal) {
      return Uri.parse('https://signal.me/#p/$normalized');
    }
    return switch (channel) {
      CommunicationChannel.call => Uri(scheme: 'tel', path: normalized),
      CommunicationChannel.sms => Uri(scheme: 'smsto', path: normalized),
      CommunicationChannel.whatsapp => Uri.https('wa.me', '/${normalized.substring(1)}'),
      CommunicationChannel.telegram => Uri.parse('https://t.me/$normalized'),
      CommunicationChannel.signal => null,
    };
  }
}
