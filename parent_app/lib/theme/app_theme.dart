import 'package:flutter/material.dart';

abstract final class AppColors {
  static const canvas = Color(0xFFF8FAFC);
  static const primary = Color(0xFFDB2B38);
  static const primaryGradientStart = Color(0xFFEF4444);
  static const primaryGradientEnd = Color(0xFFDC2626);
  static const header = Color(0xFF1E293B);
  static const info = Color(0xFF2563EB);
  static const infoBackground = Color(0xFFDBEAFE);
  static const body = Color(0xFF64748B);
  static const card = Color(0xFFFFFFFF);
  static const border = Color(0xFFE2E8F0);
  static const subtleBorder = Color(0xFFCBD5E1);
  static const success = Color(0xFF10B981);
  static const successBackground = Color(0xFFDDF7ED);
  static const successText = Color(0xFF047857);
  static const responseSuccess = Color(0xFF16A34A);
  static const primaryContainer = Color(0xFFFFDAD8);
  static const warning = Color(0xFFD97706);
  static const warningBackground = Color(0xFFFEF3C7);
  static const white = Color(0xFFFFFFFF);
}

abstract final class AppTypography {
  static const headingFontFamily = 'Plus Jakarta Sans';
  static const bodyFontFamily = 'Inter';
  static const fontFallback = ['sans-serif'];
}

abstract final class AppRadii {
  static const card = 16.0;
  static const button = 12.0;
  static const input = 12.0;
  static const header = 24.0;
  static const pill = 999.0;
}

abstract final class AppGradients {
  static const primary = LinearGradient(
    colors: [AppColors.primaryGradientStart, AppColors.primaryGradientEnd],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );
}

ThemeData buildLisKoTheme() {
  final colorScheme = ColorScheme.light(
    primary: AppColors.primary,
    onPrimary: AppColors.white,
    primaryContainer: AppColors.primaryContainer,
    onPrimaryContainer: AppColors.header,
    secondary: AppColors.info,
    onSecondary: AppColors.white,
    surface: AppColors.canvas,
    onSurface: AppColors.header,
    onSurfaceVariant: AppColors.body,
    outline: AppColors.border,
    outlineVariant: AppColors.subtleBorder,
    error: AppColors.primary,
    onError: AppColors.white,
  );
  final base = ThemeData(useMaterial3: true, colorScheme: colorScheme);
  final bodyTextTheme = base.textTheme.apply(
    fontFamily: AppTypography.bodyFontFamily,
    fontFamilyFallback: AppTypography.fontFallback,
    bodyColor: AppColors.body,
    displayColor: AppColors.header,
  );
  final textTheme = bodyTextTheme.copyWith(
    displayLarge: _heading(bodyTextTheme.displayLarge, 57, FontWeight.w700),
    displayMedium: _heading(bodyTextTheme.displayMedium, 45, FontWeight.w700),
    displaySmall: _heading(bodyTextTheme.displaySmall, 36, FontWeight.w700),
    headlineLarge: _heading(bodyTextTheme.headlineLarge, 32, FontWeight.w700),
    headlineMedium: _heading(bodyTextTheme.headlineMedium, 28, FontWeight.w700),
    headlineSmall: _heading(bodyTextTheme.headlineSmall, 24, FontWeight.w700),
    titleLarge: _heading(bodyTextTheme.titleLarge, 22, FontWeight.w700),
    titleMedium: _heading(bodyTextTheme.titleMedium, 16, FontWeight.w700),
    titleSmall: _heading(bodyTextTheme.titleSmall, 14, FontWeight.w700),
    labelLarge: _heading(bodyTextTheme.labelLarge, 14, FontWeight.w700),
  );

  return base.copyWith(
    scaffoldBackgroundColor: AppColors.canvas,
    textTheme: textTheme,
    iconTheme: const IconThemeData(size: 22, color: AppColors.body),
    dividerColor: AppColors.border,
    appBarTheme: AppBarTheme(
      backgroundColor: AppColors.canvas,
      foregroundColor: AppColors.header,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      titleTextStyle: textTheme.titleLarge,
    ),
    cardTheme: CardThemeData(
      color: AppColors.card,
      elevation: 1,
      shadowColor: AppColors.header.withValues(alpha: 0.06),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.card),
        side: const BorderSide(color: AppColors.border),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.canvas,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
      border: _inputBorder(AppColors.border),
      enabledBorder: _inputBorder(AppColors.subtleBorder),
      focusedBorder: _inputBorder(AppColors.primary, width: 1.5),
      errorBorder: _inputBorder(AppColors.primary),
      focusedErrorBorder: _inputBorder(AppColors.primary, width: 1.5),
      labelStyle: const TextStyle(color: AppColors.body),
      hintStyle: const TextStyle(color: AppColors.body),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: ButtonStyle(
        minimumSize: const WidgetStatePropertyAll(Size.fromHeight(52)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.button),
          ),
        ),
        backgroundColor: const WidgetStatePropertyAll(AppColors.primary),
        foregroundColor: const WidgetStatePropertyAll(AppColors.white),
        textStyle: WidgetStatePropertyAll(
          textTheme.labelLarge?.copyWith(
            fontFamily: AppTypography.bodyFontFamily,
          ),
        ),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ButtonStyle(
        minimumSize: const WidgetStatePropertyAll(Size.fromHeight(52)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.button),
          ),
        ),
        backgroundColor: const WidgetStatePropertyAll(AppColors.primary),
        foregroundColor: const WidgetStatePropertyAll(AppColors.white),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: ButtonStyle(
        minimumSize: const WidgetStatePropertyAll(Size.fromHeight(48)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.button),
          ),
        ),
        foregroundColor: const WidgetStatePropertyAll(AppColors.primary),
        side: const WidgetStatePropertyAll(
          BorderSide(color: AppColors.subtleBorder),
        ),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 68,
      backgroundColor: AppColors.white,
      indicatorColor: AppColors.primaryContainer,
      surfaceTintColor: Colors.transparent,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      iconTheme: WidgetStateProperty.resolveWith((states) {
        return IconThemeData(
          size: 22,
          color: states.contains(WidgetState.selected)
              ? AppColors.primary
              : AppColors.body,
        );
      }),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        return TextStyle(
          fontFamily: AppTypography.bodyFontFamily,
          fontFamilyFallback: AppTypography.fontFallback,
          fontSize: 11,
          fontWeight: states.contains(WidgetState.selected)
              ? FontWeight.w700
              : FontWeight.w500,
          color: states.contains(WidgetState.selected)
              ? AppColors.primary
              : AppColors.body,
        );
      }),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: AppColors.card,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.card),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: AppColors.card,
      surfaceTintColor: Colors.transparent,
    ),
  );
}

TextStyle? _heading(TextStyle? style, double size, FontWeight weight) {
  return style?.copyWith(
    color: AppColors.header,
    fontFamily: AppTypography.headingFontFamily,
    fontFamilyFallback: AppTypography.fontFallback,
    fontSize: size,
    fontWeight: weight,
  );
}

OutlineInputBorder _inputBorder(Color color, {double width = 1}) {
  return OutlineInputBorder(
    borderRadius: BorderRadius.circular(AppRadii.input),
    borderSide: BorderSide(color: color, width: width),
  );
}
