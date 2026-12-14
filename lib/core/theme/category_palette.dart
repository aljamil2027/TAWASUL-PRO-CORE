import 'package:material_ui/material_ui.dart';

class CategoryVisual {
  final Color color;
  final IconData icon;
  const CategoryVisual(this.color, this.icon);
}

/// Presentation only: never updates a stored category color.
abstract final class CategoryPalette {
  static const colors = <Color>[
    Color(0xFF2455A4), Color(0xFF4039A8), Color(0xFF7738A4),
    Color(0xFF006B70), Color(0xFF006B87), Color(0xFF795448),
    Color(0xFF4C5C70), Color(0xFF606628), Color(0xFFA13570),
  ];
  static const icons = <IconData>[
    Icons.label_outline, Icons.folder_outlined, Icons.bookmark_outline,
    Icons.loyalty_outlined, Icons.category_outlined, Icons.star_outline,
    Icons.flag_outlined, Icons.work_outline, Icons.group_outlined,
  ];
  static const _legacy = <String>{
    '#0D7A6F', '#15803D', '#0F766E', '#A16207', '#C2410C',
    '#047857', '#BE123C', '#B45309',
  };

  static CategoryVisual resolve(String slug, {String? storedHex}) {
    var hash = 2166136261;
    for (final unit in slug.codeUnits) {
      hash = ((hash ^ unit) * 16777619) & 0x7fffffff;
    }
    final colorIndex = hash % colors.length;
    final iconIndex = (hash ~/ colors.length) % icons.length;
    var color = colors[colorIndex];
    final hex = storedHex?.trim().toUpperCase() ?? '';
    if (!_legacy.contains(hex) && RegExp(r'^#[0-9A-F]{6}$').hasMatch(hex)) {
      final candidate = Color(0xFF000000 | int.parse(hex.substring(1), radix: 16));
      final hsv = HSVColor.fromColor(candidate);
      // User overrides cannot repurpose trust hues; grey/blue/violet/pink remain usable.
      final trustHue = hsv.saturation > 0.25 && (hsv.hue < 170 || hsv.hue >= 350);
      if (!trustHue) color = candidate;
    }
    return CategoryVisual(color, icons[iconIndex]);
  }
}
