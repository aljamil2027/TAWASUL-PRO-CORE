import 'package:material_ui/material_ui.dart';

/// Text that always renders with a left-to-right base direction.
///
/// The app defaults to Arabic RTL, where an international phone number like
/// `+967777123456` inverts to `967777123456+` and a filename like
/// `جهات الاتصال.vcf` inverts to `vcf.جهات الاتصال`. Wrapping those values in
/// an explicit `Directionality(textDirection: TextDirection.ltr, ...)`
/// (mirrored onto the [Text] itself for direct testability) keeps them stable
/// while surrounding Arabic copy stays RTL.
class LtrText extends StatelessWidget {
  final String text;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;
  final TextAlign? textAlign;

  const LtrText(
    this.text, {
    super.key,
    this.style,
    this.maxLines,
    this.overflow,
    this.textAlign,
  });

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Text(
        text,
        textDirection: TextDirection.ltr,
        style: style,
        maxLines: maxLines,
        overflow: overflow,
        textAlign: textAlign,
      ),
    );
  }
}
