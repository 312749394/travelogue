import 'package:flutter/material.dart';

abstract final class AppColors {
  static const canvas = Color(0xFFF4F7F7);
  static const surface = Color(0xFFFFFFFF);
  static const ink = Color(0xFF203039);
  static const muted = Color(0xFF5C6870);
  static const border = Color(0xFFDDE5E6);
  static const primary = Color(0xFF315A70);
  static const primarySoft = Color(0xFFE8F0F3);
  static const green = Color(0xFF2D6657);
  static const greenDark = Color(0xFF2D6657);
  static const greenSoft = Color(0xFFE5F2EA);
  static const amber = Color(0xFF8B5A26);
  static const amberSoft = Color(0xFFFFF1DC);
  static const darkCanvas = Color(0xFF17242B);
  static const darkSurface = Color(0xFF22333C);
}

abstract final class AppSpace {
  static const xxs = 4.0;
  static const xs = 8.0;
  static const sm = 12.0;
  static const md = 16.0;
  static const lg = 20.0;
  static const xl = 32.0;
  static const xxl = 40.0;
}

abstract final class AppRadius {
  static const sm = 10.0;
  static const md = 16.0;
  static const lg = 20.0;
}

abstract final class AppTheme {
  static final light = _theme(Brightness.light);
  static final dark = _theme(Brightness.dark);

  static ThemeData _theme(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final scheme = ColorScheme.fromSeed(
      seedColor: AppColors.primary,
      brightness: brightness,
      primary: dark ? const Color(0xFFA9CEDF) : AppColors.primary,
      onPrimary: dark ? const Color(0xFF17313F) : Colors.white,
      primaryContainer: dark ? const Color(0xFF294758) : AppColors.primarySoft,
      onPrimaryContainer: dark ? const Color(0xFFD7EDF5) : AppColors.primary,
      surface: dark ? AppColors.darkSurface : AppColors.surface,
      onSurface: dark ? const Color(0xFFF0F6F7) : AppColors.ink,
      onSurfaceVariant: dark ? const Color(0xFFB4C5CC) : AppColors.muted,
      outline: dark ? const Color(0xFF48606B) : AppColors.border,
      error: dark ? const Color(0xFFFFB4AB) : const Color(0xFFA02D26),
    );
    final base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: dark ? AppColors.darkCanvas : AppColors.canvas,
      splashFactory: InkSparkle.splashFactory,
    );
    final text = base.textTheme.apply(
      bodyColor: scheme.onSurface,
      displayColor: scheme.onSurface,
    );
    return base.copyWith(
      textTheme: text.copyWith(
        displaySmall: text.displaySmall?.copyWith(
          fontWeight: FontWeight.w700,
          letterSpacing: -1,
        ),
        headlineMedium: text.headlineMedium?.copyWith(
          fontSize: 32,
          fontWeight: FontWeight.w600,
          letterSpacing: -.8,
        ),
        titleLarge: text.titleLarge?.copyWith(fontWeight: FontWeight.w600),
        titleMedium: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        bodyLarge: text.bodyLarge?.copyWith(height: 1.45),
        bodyMedium: text.bodyMedium?.copyWith(height: 1.4),
      ),
      dividerColor: scheme.outline,
      cardTheme: CardThemeData(
        elevation: dark ? 0 : 1,
        shadowColor: const Color(0xFF426072).withValues(alpha: .12),
        margin: EdgeInsets.zero,
        color: scheme.surface,
        shape: RoundedRectangleBorder(
          side: BorderSide(
            color: scheme.outline.withValues(alpha: dark ? .32 : .4),
          ),
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 52),
          backgroundColor: scheme.primary,
          foregroundColor: scheme.onPrimary,
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(26),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: scheme.primary,
          minimumSize: const Size(48, 48),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, 48),
          foregroundColor: scheme.primary,
          side: BorderSide(color: scheme.outline),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surface,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
          borderSide: BorderSide(color: scheme.outline),
        ),
      ),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: scheme.surface,
        selectedColor: scheme.primaryContainer,
        side: BorderSide(color: scheme.outline.withValues(alpha: .5)),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: scheme.surface,
        shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(AppRadius.lg)),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(minimumSize: const Size.square(48)),
      ),
    );
  }
}
