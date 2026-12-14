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

  /// Keep the filename stem in its own direction and the dot and extension
  /// in a separate LTR run. Strip embedded overrides only from display text.
  factory LtrText.filename(String name, {TextStyle? style, TextOverflow? overflow}) {
    final clean = name.replaceAll(RegExp(r'[\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]'), '');
    final dot = clean.lastIndexOf('.');
    final label = dot > 0 && dot < clean.length - 1
        ? '\u2066\u2068${clean.substring(0, dot)}\u2069\u200e${clean.substring(dot)}\u2069'
        : clean;
    return LtrText(label, style: style, overflow: overflow);
  }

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

/// Separates a filename's extension from its RTL stem for stable geometry.
class LtrFilename extends StatelessWidget {
  final String name;
  final TextStyle? style;
  final TextOverflow? overflow;
  const LtrFilename(this.name, {this.style, this.overflow, super.key});

  @override
  Widget build(BuildContext context) {
    final clean = name.replaceAll(RegExp(r'[\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]'), '');
    final dot = clean.lastIndexOf('.');
    final hasExtension = dot > 0 && dot < clean.length - 1;
    final stem = hasExtension ? clean.substring(0, dot) : clean;
    final extension = hasExtension ? clean.substring(dot) : '';
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Row(textDirection: TextDirection.ltr, mainAxisSize: MainAxisSize.min, children: <Widget>[
        Flexible(child: Text(stem, style: style, maxLines: 1, overflow: overflow ?? TextOverflow.ellipsis)),
        if (extension.isNotEmpty) Text(extension, textDirection: TextDirection.ltr, style: style, maxLines: 1),
      ]),
    );
  }
}
