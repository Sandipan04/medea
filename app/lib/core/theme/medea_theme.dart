import 'package:material_ui/material_ui.dart';

/// Re:ANIME-inspired dark palette.
///
/// A high-contrast, clutter-free canvas: near-black obsidian backgrounds,
/// slightly lifted card surfaces, a hairline border, one crimson accent, and a
/// two-step text hierarchy.
abstract final class MedeaColors {
  /// App background / canvas.
  static const Color background = Color(0xFF0B0D12);

  /// Elevated card / rail surface.
  static const Color surface = Color(0xFF141821);

  /// A slightly brighter surface used for hover and nested tiles.
  static const Color surfaceHigh = Color(0xFF1B2130);

  /// Hairline border around cards and dividers.
  static const Color border = Color(0xFF222836);

  /// Crisp electric crimson accent.
  static const Color accent = Color(0xFFE53955);

  /// Low-opacity accent used for selection indicators.
  static const Color accentSoft = Color(0x2EE53955);

  /// Primary text.
  static const Color textPrimary = Color(0xFFF3F5F8);

  /// Muted secondary text.
  static const Color textSecondary = Color(0xFF9AA4B2);

  /// Detail/success colour (watched state).
  static const Color success = Color(0xFF4CAF7D);
}

/// Medea's Material 3 dark theme and design tokens.
abstract final class MedeaTheme {
  const MedeaTheme._();

  /// Restrained corner radius used on cards and buttons.
  static const double radius = 12;

  /// Smaller radius for chips and inputs.
  static const double radiusSmall = 10;

  /// Horizontal screen padding.
  static const double pagePadding = 24;

  static ThemeData dark() {
    final scheme =
        ColorScheme.fromSeed(
          seedColor: MedeaColors.accent,
          brightness: Brightness.dark,
        ).copyWith(
          primary: MedeaColors.accent,
          onPrimary: Colors.white,
          secondary: MedeaColors.accent,
          onSecondary: Colors.white,
          surface: MedeaColors.surface,
          onSurface: MedeaColors.textPrimary,
          onSurfaceVariant: MedeaColors.textSecondary,
          outline: MedeaColors.border,
          outlineVariant: MedeaColors.border,
          surfaceContainerHighest: MedeaColors.surfaceHigh,
        );

    final base = ThemeData(
      brightness: Brightness.dark,
      colorScheme: scheme,
      useMaterial3: true,
    );

    return base.copyWith(
      scaffoldBackgroundColor: MedeaColors.background,
      canvasColor: MedeaColors.background,
      hoverColor: MedeaColors.surfaceHigh,
      focusColor: MedeaColors.accentSoft,
      iconTheme: const IconThemeData(color: MedeaColors.textPrimary),
      appBarTheme: const AppBarThemeData(
        backgroundColor: MedeaColors.background,
        foregroundColor: MedeaColors.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
      cardTheme: CardThemeData(
        color: MedeaColors.surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: const BorderSide(color: MedeaColors.border),
        ),
      ),
      inputDecorationTheme: InputDecorationThemeData(
        filled: true,
        fillColor: MedeaColors.surface,
        isDense: true,
        hintStyle: const TextStyle(color: MedeaColors.textSecondary),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        border: _outline(MedeaColors.border),
        enabledBorder: _outline(MedeaColors.border),
        focusedBorder: _outline(MedeaColors.accent),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: MedeaColors.surface,
        selectedColor: MedeaColors.accent,
        side: const BorderSide(color: MedeaColors.border),
        labelStyle: const TextStyle(
          color: MedeaColors.textSecondary,
          fontSize: 12,
        ),
        secondaryLabelStyle: const TextStyle(
          color: Colors.white,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusSmall),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: MedeaColors.border,
        thickness: 1,
        space: 1,
      ),
      tooltipTheme: const TooltipThemeData(
        decoration: BoxDecoration(
          color: MedeaColors.surfaceHigh,
          borderRadius: BorderRadius.all(Radius.circular(6)),
        ),
        textStyle: TextStyle(color: MedeaColors.textPrimary, fontSize: 12),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: MedeaColors.background,
        indicatorColor: MedeaColors.accentSoft,
        selectedIconTheme: const IconThemeData(color: MedeaColors.accent),
        unselectedIconTheme: const IconThemeData(
          color: MedeaColors.textSecondary,
        ),
        selectedLabelTextStyle: const TextStyle(
          color: MedeaColors.textPrimary,
          fontWeight: FontWeight.w600,
          fontSize: 12,
        ),
        unselectedLabelTextStyle: const TextStyle(
          color: MedeaColors.textSecondary,
          fontSize: 12,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: MedeaColors.surface,
        indicatorColor: MedeaColors.accentSoft,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        labelTextStyle: const WidgetStatePropertyAll<TextStyle>(
          TextStyle(
            color: MedeaColors.textSecondary,
            fontSize: 12,
            fontWeight: FontWeight.w500,
          ),
        ),
        iconTheme: WidgetStateProperty.resolveWith<IconThemeData>((states) {
          final selected = states.contains(WidgetState.selected);
          return IconThemeData(
            color: selected ? MedeaColors.accent : MedeaColors.textSecondary,
          );
        }),
      ),
      textTheme: base.textTheme.copyWith(
        headlineMedium: const TextStyle(
          fontSize: 30,
          height: 1.1,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.5,
          color: MedeaColors.textPrimary,
        ),
        headlineSmall: const TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w700,
          color: MedeaColors.textPrimary,
        ),
        titleLarge: const TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: MedeaColors.textPrimary,
        ),
        titleMedium: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          color: MedeaColors.textPrimary,
        ),
        bodyLarge: const TextStyle(
          fontSize: 15,
          height: 1.45,
          color: MedeaColors.textPrimary,
        ),
        bodyMedium: const TextStyle(
          fontSize: 14,
          height: 1.45,
          color: MedeaColors.textPrimary,
        ),
        bodySmall: const TextStyle(
          fontSize: 12,
          color: MedeaColors.textSecondary,
        ),
        labelSmall: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w500,
          color: MedeaColors.textSecondary,
        ),
      ),
    );
  }

  static OutlineInputBorder _outline(Color color) {
    return OutlineInputBorder(
      borderRadius: BorderRadius.circular(radiusSmall),
      borderSide: BorderSide(color: color),
    );
  }
}
