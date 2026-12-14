import 'package:material_ui/material_ui.dart';

/// Shared, system-font Material 3 design tokens.
abstract final class AppTokens {
  static const primary = Color(0xFF0F6E52);
  static const background = Color(0xFFF3F8F5);
  static const ink = Color(0xFF16241E);
  static const muted = Color(0xFF54655D);
  static const divider = Color(0xFFDCE8E1);
  static const darkBackground = Color(0xFF101D17);
  static const darkSurface = Color(0xFF192820);
  static const darkInk = Color(0xFFE1EFE7);
  static const darkMuted = Color(0xFFB6C9BD);
  static const darkPrimary = Color(0xFF83D8B6);
  static const call = Color(0xFF0F6E52);
  static const whatsapp = Color(0xFF1A9E50);
  static const sms = Color(0xFF3F51B5);
  static const telegram = Color(0xFF1C8BC0);
  static const signal = Color(0xFF3A6FE0);
  static const cardRadius = 22.0;
  static const pillRadius = 10.0;

  static ThemeData theme(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final surface = dark ? darkSurface : Colors.white;
    final foreground = dark ? darkInk : ink;
    final scheme = ColorScheme.fromSeed(seedColor: primary, brightness: brightness).copyWith(
      primary: dark ? darkPrimary : primary,
      onPrimary: dark ? darkBackground : Colors.white,
      surface: surface,
      onSurface: foreground,
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: dark ? darkBackground : background,
      dividerColor: dark ? const Color(0xFF40564A) : divider,
      cardTheme: CardThemeData(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(cardRadius))),
      chipTheme: ChipThemeData(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(pillRadius))),
      inputDecorationTheme: const InputDecorationTheme(border: OutlineInputBorder(), filled: true),
    );
  }
}
