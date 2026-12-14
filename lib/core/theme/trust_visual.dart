import 'package:material_ui/material_ui.dart';
import '../identity/identity_models.dart';

class TrustVisual {
  final String label;
  final IconData? icon;
  final Color? lightColor;
  final Color? darkColor;
  const TrustVisual(this.label, this.icon, this.lightColor, this.darkColor);

  Color? color(Brightness brightness) => brightness == Brightness.dark ? darkColor : lightColor;

  static TrustVisual forLevel(TrustLevel level) => switch (level) {
    TrustLevel.veryTrusted => const TrustVisual('موثوق جداً', Icons.admin_panel_settings_outlined, Color(0xFF07523A), Color(0xFF86DBB6)),
    TrustLevel.trusted => const TrustVisual('موثوق', Icons.verified_user_outlined, Color(0xFF176B38), Color(0xFF91D9A7)),
    TrustLevel.unknown => const TrustVisual('', null, null, null),
    TrustLevel.needsFollowUp => const TrustVisual('بحاجة إلى متابعة', Icons.schedule, Color(0xFF805500), Color(0xFFFFD083)),
    TrustLevel.suspicious => const TrustVisual('مشبوه', Icons.warning_amber_rounded, Color(0xFF994000), Color(0xFFFFBB89)),
    TrustLevel.spam => const TrustVisual('مزعج', Icons.block, Color(0xFFB3261E), Color(0xFFFFB4AB)),
    TrustLevel.blocked => const TrustVisual('محظور', Icons.block, Color(0xFFB3261E), Color(0xFFFFB4AB)),
    TrustLevel.potentialFraud => const TrustVisual('احتيال محتمل', Icons.report_gmailerrorred_outlined, Color(0xFFB3261E), Color(0xFFFFB4AB)),
  };
}

/// Unknown deliberately has no indicator or reserved space.
class TrustChip extends StatelessWidget {
  final TrustLevel level;
  const TrustChip({required this.level, super.key});
  @override
  Widget build(BuildContext context) {
    final visual = TrustVisual.forLevel(level);
    final color = visual.color(Theme.of(context).brightness);
    if (color == null) return const SizedBox.shrink();
    return Chip(
      side: BorderSide(color: color),
      avatar: Icon(visual.icon, color: color, size: 18),
      label: Text(visual.label, style: TextStyle(color: color)),
      backgroundColor: Theme.of(context).colorScheme.surface,
      visualDensity: VisualDensity.compact,
    );
  }
}

class TrustEdge extends StatelessWidget {
  final TrustLevel level;
  const TrustEdge({required this.level, super.key});
  @override
  Widget build(BuildContext context) {
    final color = TrustVisual.forLevel(level).color(Theme.of(context).brightness);
    return color == null ? const SizedBox.shrink() : Container(width: 4, color: color);
  }
}
