import 'package:material_ui/material_ui.dart';
import '../text/arabic_text_normalizer.dart';

/// Returns the original, not normalized, visible letter after an honorific.
String? contactInitial(String name) {
  final tokens = name.trim().split(RegExp(r'\s+')).where((part) => part.isNotEmpty).toList();
  if (tokens.isEmpty) return null;
  var index = 0;
  while (index < tokens.length - 1) {
    final probe = '${tokens[index]} س';
    if (ArabicTextNormalizer.stripLeadingHonorifics(probe) == ArabicTextNormalizer.normalizeForComparison(probe)) break;
    index++;
  }
  var token = tokens[index];
  final honorificProbe = '$token س';
  final isHonorific = ArabicTextNormalizer.stripLeadingHonorifics(honorificProbe) !=
      ArabicTextNormalizer.normalizeForComparison(honorificProbe);
  if (!isHonorific && token.startsWith('ال') && token.length > 2 &&
      RegExp(r'[\u0621-\u064A\u066E-\u06D3]').hasMatch(token[2])) {
    token = token.substring(2);
  }
  final visible = RegExp(r'[\u0621-\u064A\u066E-\u06D3A-Za-z]').firstMatch(token);
  return visible?.group(0);
}

class ContactInitial extends StatelessWidget {
  final String name;
  final TextStyle? style;
  final double? iconSize;
  const ContactInitial(this.name, {this.style, this.iconSize, super.key});
  @override
  Widget build(BuildContext context) {
    final initial = contactInitial(name);
    if (initial != null) return Text(initial, style: style);
    return Icon(RegExp(r'[0-9٠-٩۰-۹]').hasMatch(name) ? Icons.phone_outlined : Icons.person_outline, size: iconSize);
  }
}
