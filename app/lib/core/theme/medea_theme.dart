import 'package:material_ui/material_ui.dart';

/// Selectable accent presets for the Re:ANIME-inspired dark UI.
///
/// The choice is persisted in [AppPreferences] so the whole app can be retinted
/// without a restart.
enum MedeaAccent {
  crimson('Crimson', Color(0xFFE53955)),
  reanimeLime('Lime', Color(0xFFA3E635));

  const MedeaAccent(this.label, this.color);

  /// Human readable label for the Settings selector.
  final String label;

  /// The accent swatch used across the UI.
  final Color color;
}

/// Re:ANIME-inspired dark palette.
///
/// A high-contrast, clutter-free canvas: near-black obsidian backgrounds,
/// slightly lifted card surfaces, a hairline border, one accent, and a two-step
/// text hierarchy.
abstract final class MedeaColors {
  /// App background / canvas.
  static const Color background = Color(0xFF06070A);

  /// Elevated card / rail surface.
  static const Color surface = Color(0xFF11141B);

  /// A slightly brighter surface used for elevated panels and nested tiles.
  static const Color surfaceHigh = Color(0xFF161A24);

  /// Crisp 1px border around cards and dividers.
  static const Color border = Color(0xFF1F2533);

  /// Default crimson accent (kept for call sites that need a compile-time
  /// constant). Prefer [MedeaTheme.accentOf] inside widgets.
  static const Color accent = Color(0xFFE53955);

  /// Low-opacity crimson accent used for legacy selection indicators.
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

  /// The active accent colour for [context].
  static Color accentOf(BuildContext context) =>
      Theme.of(context).colorScheme.primary;

  /// The active low-opacity accent wash for [context].
  static Color accentSoftOf(BuildContext context) =>
      accentOf(context).withValues(alpha: 0.16);

  /// On-accent foreground that stays legible for both presets.
  static Color onAccentOf(MedeaAccent accent) =>
      accent == MedeaAccent.reanimeLime ? Colors.black : Colors.white;

  static ThemeData dark({MedeaAccent accent = MedeaAccent.crimson}) {
    final accentColor = accent.color;
    final onAccent = onAccentOf(accent);
    final accentSoft = accentColor.withValues(alpha: 0.16);

    final scheme =
        ColorScheme.fromSeed(
          seedColor: accentColor,
          brightness: Brightness.dark,
        ).copyWith(
          primary: accentColor,
          onPrimary: onAccent,
          secondary: accentColor,
          onSecondary: onAccent,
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
      focusColor: accentSoft,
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
        focusedBorder: _outline(accentColor),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: MedeaColors.surface,
        selectedColor: accentColor,
        side: const BorderSide(color: MedeaColors.border),
        labelStyle: const TextStyle(
          color: MedeaColors.textSecondary,
          fontSize: 12,
        ),
        secondaryLabelStyle: TextStyle(
          color: onAccent,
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
        indicatorColor: accentSoft,
        selectedIconTheme: IconThemeData(color: accentColor),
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
        indicatorColor: accentSoft,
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
            color: selected ? accentColor : MedeaColors.textSecondary,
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
