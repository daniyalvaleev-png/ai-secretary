import 'package:material_ui/material_ui.dart';

import 'app_tokens.dart';

/// Unified AI Secretary Design System.
/// Disciplined slate/obsidian surfaces, 1px hairline borders, clear typographic
/// hierarchy, and semantic status colors without noisy gradients.
const _accentLight = Color(0xFF4338CA); // refined indigo
const _accentDark = Color(0xFF818CF8);

ThemeData buildTheme(Brightness brightness) {
  final light = brightness == Brightness.light;
  final base = ColorScheme.fromSeed(
    seedColor: light ? _accentLight : _accentDark,
    brightness: brightness,
  );
  final scheme = light
      ? base.copyWith(
          primary: _accentLight,
          surface: const Color(0xFFF7F8FA),
          surfaceContainerLowest: Colors.white,
          surfaceContainerLow: const Color(0xFFF9FAFB),
          surfaceContainer: Colors.white,
          surfaceContainerHigh: const Color(0xFFF1F3F6),
          surfaceContainerHighest: const Color(0xFFE9ECF2),
          outlineVariant: const Color(0xFFE2E6EE),
          onSurface: const Color(0xFF111827),
          onSurfaceVariant: const Color(0xFF5B6475),
        )
      : base.copyWith(
          primary: _accentDark,
          surface: const Color(0xFF0F1117),
          surfaceContainerLowest: const Color(0xFF141720),
          surfaceContainerLow: const Color(0xFF161A24),
          surfaceContainer: const Color(0xFF191D28),
          surfaceContainerHigh: const Color(0xFF212636),
          surfaceContainerHighest: const Color(0xFF2A3042),
          outlineVariant: const Color(0xFF293040),
          onSurface: const Color(0xFFF3F4F6),
          onSurfaceVariant: const Color(0xFF9CA3AF),
        );

  final typography = Typography.material2021();
  final baseTextTheme = light ? typography.black : typography.white;
  final bodyFont = baseTextTheme.bodyMedium?.fontFamily;

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleSpacing: AppSpacing.lg,
      titleTextStyle: TextStyle(
        fontFamily: bodyFont,
        fontSize: 20,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.3,
        color: scheme.onSurface,
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: scheme.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadii.card,
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surfaceContainer,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      shape: RoundedRectangleBorder(
        borderRadius: AppRadii.dialog,
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surfaceContainer,
      surfaceTintColor: Colors.transparent,
      indicatorColor: scheme.primary.withValues(alpha: light ? 0.12 : 0.2),
      height: 64,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => TextStyle(
          fontFamily: bodyFont,
          fontSize: 11.5,
          fontWeight: states.contains(WidgetState.selected)
              ? FontWeight.w700
              : FontWeight.w500,
          color: states.contains(WidgetState.selected)
              ? scheme.primary
              : scheme.onSurfaceVariant,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: scheme.surfaceContainerLow,
      indicatorColor: scheme.primary.withValues(alpha: light ? 0.12 : 0.2),
      selectedIconTheme: IconThemeData(color: scheme.primary, size: 20),
      unselectedIconTheme: IconThemeData(
        color: scheme.onSurfaceVariant,
        size: 20,
      ),
      selectedLabelTextStyle: TextStyle(
        fontFamily: bodyFont,
        color: scheme.primary,
        fontWeight: FontWeight.w600,
        fontSize: 13,
      ),
      unselectedLabelTextStyle: TextStyle(
        fontFamily: bodyFont,
        color: scheme.onSurfaceVariant,
        fontWeight: FontWeight.w500,
        fontSize: 13,
      ),
    ),
    chipTheme: ChipThemeData(
      shape: RoundedRectangleBorder(borderRadius: AppRadii.chip),
      side: BorderSide(color: scheme.outlineVariant),
      selectedColor: scheme.primary.withValues(alpha: light ? 0.12 : 0.22),
      backgroundColor: scheme.surfaceContainer,
      labelStyle: TextStyle(
        fontFamily: bodyFont,
        fontSize: 13,
        fontWeight: FontWeight.w500,
        color: scheme.onSurface,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: light ? Colors.white : scheme.surfaceContainerHigh,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: AppRadii.control,
        borderSide: BorderSide(color: scheme.outlineVariant),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: AppRadii.control,
        borderSide: BorderSide(color: scheme.outlineVariant),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: AppRadii.control,
        borderSide: BorderSide(color: scheme.primary, width: 1.5),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, AppSpacing.minTouchTarget),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        shape: RoundedRectangleBorder(borderRadius: AppRadii.control),
        textStyle: TextStyle(fontFamily: bodyFont, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, AppSpacing.minTouchTarget),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        side: BorderSide(color: scheme.outlineVariant),
        shape: RoundedRectangleBorder(borderRadius: AppRadii.control),
        textStyle: TextStyle(fontFamily: bodyFont, fontWeight: FontWeight.w600),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 42),
        shape: RoundedRectangleBorder(borderRadius: AppRadii.control),
        textStyle: TextStyle(fontFamily: bodyFont, fontWeight: FontWeight.w500),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: AppRadii.control),
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant, thickness: 1),
  );
}

ThemeMode parseThemeMode(String raw) => switch (raw.toLowerCase()) {
  'light' => ThemeMode.light,
  'dark' => ThemeMode.dark,
  _ => ThemeMode.system,
};

(Color bg, Color fg) statusColors(BuildContext context, String status) {
  final s = Theme.of(context).colorScheme;
  final light = Theme.of(context).brightness == Brightness.light;
  return switch (status) {
    'pending' || 'retrying' || 'warn' =>
      light
          ? (const Color(0xFFFEF3C7), const Color(0xFF92400E))
          : (const Color(0xFF3A2A08), const Color(0xFFFCD34D)),
    'draft_ready' || 'running' || 'syncing' =>
      light
          ? (const Color(0xFFE0E7FF), const Color(0xFF3730A3))
          : (const Color(0xFF1E2448), const Color(0xFFA5B4FC)),
    'draft_failed' || 'send_unknown' || 'failed' || 'dead' || 'error' =>
      light
          ? (const Color(0xFFFEE2E2), const Color(0xFF991B1B))
          : (const Color(0xFF3F1518), const Color(0xFFFCA5A5)),
    'drafting' || 'sending' => (s.secondaryContainer, s.onSecondaryContainer),
    'sent' ||
    'done' ||
    'approved' ||
    'confirmed' ||
    'completed' ||
    'delivered' ||
    'ok' ||
    'idle' =>
      light
          ? (const Color(0xFFD1FAE5), const Color(0xFF065F46))
          : (const Color(0xFF0E3426), const Color(0xFF6EE7B7)),
    _ => (s.surfaceContainerHighest, s.onSurfaceVariant),
  };
}
