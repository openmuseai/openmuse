import 'package:flutter/material.dart';

abstract final class OpenMuseLoginColors {
  static const linkLight = Color(0xff245fc4);
  static const linkDark = Color(0xffa8c7fa);
  static const primaryText = Color(0xff21232a);
  static const secondaryText = Color(0xff6f748c);
  static const tertiaryText = Color(0xff989eb7);
  static const border = Color(0xffe4e8f5);
  static const action = Color(0xff00b5ff);
  static const actionHover = Color(0xff0092d6);
  static const error = Color(0xffe71d32);
  static const background = Color(0xffffffff);
}

abstract final class OpenMuseLoginSpacing {
  static const xs = 4.0;
  static const s = 6.0;
  static const m = 8.0;
  static const l = 12.0;
  static const xl = 16.0;
  static const xxl = 20.0;
}

abstract final class OpenMuseLoginTheme {
  static ThemeData data({
    Brightness brightness = Brightness.light,
    ThemeData? base,
  }) {
    final colors = ColorScheme.fromSeed(
      seedColor: const Color(0xff536747),
      brightness: brightness,
    );
    final dark = brightness == Brightness.dark;
    // The shell owns bundled font families and local CJK fallbacks.
    final typography =
        base?.textTheme ?? ThemeData(brightness: brightness).textTheme;
    return ThemeData(
      useMaterial3: true,
      colorScheme: colors.copyWith(
        primary: dark ? const Color(0xffe7ebe2) : const Color(0xff202320),
        onPrimary: dark ? const Color(0xff202320) : Colors.white,
      ),
      scaffoldBackgroundColor: dark
          ? const Color(0xff191c19)
          : const Color(0xfff6f7f4),
      textTheme: typography.copyWith(
        headlineSmall: (typography.headlineSmall ?? const TextStyle()).copyWith(
          fontSize: 26,
          fontWeight: FontWeight.w600,
          color: colors.onSurface,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.surfaceContainerLowest,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 16,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: colors.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: colors.outlineVariant),
        ),
      ),
    );
  }
}
