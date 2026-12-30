import 'package:material_ui/material_ui.dart';

/// Unified layout, spacing, radius, and responsive breakpoint tokens
/// for AI Secretary (v0.6.1 Package 4).
///
/// Centralizing these tokens keeps light/dark themes consistent across all
/// screens and preserves a clean seam for a future full visual redesign.
abstract final class AppBreakpoints {
  /// Compact phones (320–599 logical px). Uses bottom navigation bar and stacked fields.
  static const double compact = 600;

  /// Tablet portrait / medium windows (600–839 logical px). Uses compact rail.
  static const double medium = 720;

  /// Legacy wide threshold (>= 840 logical px) & expanded desktop (>= 1040 px).
  static const double expanded = 1040;

  /// Threshold below which side-by-side form/action rows stack vertically.
  static const double formStack = 460;
}

abstract final class AppSpacing {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;

  static const double pageMaxWidth = 1040;
  static const double formMaxWidth = 640;
  static const double authCardMaxWidth = 420;
  static const double minTouchTarget = 44;

  static EdgeInsets pagePadding(BuildContext context, {double bottom = 32}) {
    final width = MediaQuery.sizeOf(context).width;
    final horizontal = width < 360 ? md : lg;
    return EdgeInsets.fromLTRB(horizontal, sm, horizontal, bottom);
  }
}

abstract final class AppRadii {
  static const double sm = 6;
  static const double md = 10;
  static const double lg = 12;
  static const double xl = 14;

  static final BorderRadius chip = BorderRadius.circular(8);
  static final BorderRadius pill = BorderRadius.circular(sm);
  static final BorderRadius control = BorderRadius.circular(md);
  static final BorderRadius card = BorderRadius.circular(lg);
  static final BorderRadius dialog = BorderRadius.circular(xl);
}
