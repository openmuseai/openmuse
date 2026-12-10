import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import '../lib/src/login_theme.dart';

void main() {
  for (final brightness in Brightness.values) {
    test('login preserves the shell bundled font chain in $brightness', () {
      final base = ThemeData(
        brightness: brightness,
        fontFamily: 'Bundled UI',
        fontFamilyFallback: const ['Bundled Han', 'Bundled Symbols'],
      );
      final login = OpenMuseLoginTheme.data(brightness: brightness, base: base);
      for (final style in [
        login.textTheme.bodyMedium,
        login.textTheme.headlineSmall,
        login.textTheme.labelLarge,
      ]) {
        expect(style!.fontFamily, 'Bundled UI');
        expect(style.fontFamilyFallback, ['Bundled Han', 'Bundled Symbols']);
      }
      expect(login.brightness, brightness);
    });
  }
}
