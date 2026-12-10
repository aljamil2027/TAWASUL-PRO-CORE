import 'package:material_ui/material_ui.dart';

bool isArabic(BuildContext context) {
  return Localizations.localeOf(context).languageCode == 'ar';
}

String tr(BuildContext context, String arabic, String english) {
  return isArabic(context) ? arabic : english;
}
