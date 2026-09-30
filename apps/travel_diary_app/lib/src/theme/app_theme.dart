import 'package:flutter/material.dart';

import 'journal_transitions.dart';

abstract final class AppColors {
  // 暖纸手账风（2026-09-30 定稿）
  static const canvas = Color(0xFFFAF6EE); // 暖纸底
  static const surface = Color(0xFFFFFDF8); // 纸片卡底
  static const ink = Color(0xFF2E2A26); // 暖墨主文字
  static const muted = Color(0xFF8A7A6B); // 暖灰次要文字
  static const border = Color(0xFFE8DCC8); // 暖分隔线
  static const primary = Color(0xFFB4552D); // 陶土红主色
  static const primarySoft = Color(0xFFF5E6D8); // 陶土浅底
  static const gold = Color(0xFFC99A2E); // 哑光金点缀
  static const tape = Color(0xFFE4C98F); // 和纸胶带
  static const green = Color(0xFF2D6657);
  static const greenDark = Color(0xFF2D6657);
  static const greenSoft = Color(0xFFE5F2EA);
  static const amber = Color(0xFF8B5A26);
  static const amberSoft = Color(0xFFFFF1DC);
  static const darkCanvas = Color(0xFF191C1D); // 暖深底
  static const darkSurface = Color(0xFF24282A);
  static const darkInk = Color(0xFFECE8E1); // 奶油文字
  static const darkPrimary = Color(0xFFE6A080); // 琥珀主色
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
      primary: dark ? AppColors.darkPrimary : AppColors.primary,
      onPrimary: dark ? const Color(0xFF2A1A10) : Colors.white,
      primaryContainer: dark ? const Color(0xFF48352E) : AppColors.primarySoft,
      onPrimaryContainer: dark ? const Color(0xFFECE8E1) : AppColors.primary,
      surfaceContainerHighest:
          dark ? const Color(0xFF303638) : const Color(0xFFF0EAE0),
      surfaceContainerLow:
          dark ? const Color(0xFF202426) : const Color(0xFFF5F0E7),
      surface: dark ? AppColors.darkSurface : AppColors.surface,
      onSurface: dark ? AppColors.darkInk : AppColors.ink,
      onSurfaceVariant: dark ? const Color(0xFFB9B5AE) : AppColors.muted,
      outline: dark ? const Color(0xFF42484A) : AppColors.border,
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
      pageTransitionsTheme: const PageTransitionsTheme(builders: {
        TargetPlatform.android: JournalPageTransitionsBuilder(),
        TargetPlatform.iOS: JournalPageTransitionsBuilder(),
        TargetPlatform.windows: JournalPageTransitionsBuilder(),
        TargetPlatform.macOS: JournalPageTransitionsBuilder(),
        TargetPlatform.linux: JournalPageTransitionsBuilder(),
      }),
      textTheme: text.copyWith(
        displaySmall: text.displaySmall?.copyWith(
          fontFamily: 'JournalSerif',
          fontWeight: FontWeight.w700,
          letterSpacing: -1,
        ),
        headlineMedium: text.headlineMedium?.copyWith(
          fontFamily: 'JournalSerif',
          fontSize: 32,
          fontWeight: FontWeight.w600,
          letterSpacing: -.8,
        ),
        titleLarge: text.titleLarge?.copyWith(
          fontFamily: 'JournalSerif',
          fontWeight: FontWeight.w600,
        ),
        titleMedium: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        bodyLarge: text.bodyLarge?.copyWith(height: 1.45),
        bodyMedium: text.bodyMedium?.copyWith(height: 1.4),
      ),
      dividerColor: scheme.outline,
      dividerTheme:
          DividerThemeData(color: scheme.outline.withValues(alpha: .6)),
      cardTheme: CardThemeData(
        elevation: 0,
        // 暖柔阴影代替硬边框
        shadowColor: const Color(0xFF8A6B4A).withValues(alpha: .12),
        margin: EdgeInsets.zero,
        color: scheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 52),
          backgroundColor: scheme.primary,
          foregroundColor: scheme.onPrimary,
          textStyle: text.labelLarge
              ?.copyWith(fontSize: 16, fontWeight: FontWeight.w600),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(26),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: scheme.primary,
          minimumSize: const Size(48, 48),
          textStyle: text.labelLarge
              ?.copyWith(fontSize: 15, fontWeight: FontWeight.w600),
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
