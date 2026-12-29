import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

/// WenHeChat — Apple HIG & Liquid Glass Design Tokens
///
/// Informed by dickwu/apple-design-skill:
/// - Two layers: opaque grouped content beneath, translucent Liquid Glass above
/// - Contrast-checked accent fills (`#0071EC` >= 4.5:1 with white text)
/// - Concentric radii (10, 14, 22, 28, pill) & soft layered elevation
class AppColors {
  AppColors._();

  // ---------- Apple Semantic Light Surfaces ----------
  static const bg = Color(0xFFF2F2F7); // systemGroupedBackground
  static const bgElevated = Color(0xFFF2F2F7);
  static const card = Color(0xFFFFFFFF); // secondarySystemGroupedBackground
  static const ink = Color(0xFF000000); // label
  static const ink2 = Color(0xBA3C3C43); // 73% secondaryLabel (>= 4.5:1)
  static const label3 = Color(0x663C3C43); // tertiary (icons/decoration only)
  static const separator = Color(0x2E3C3C43); // hairline separator
  static const line = Color(0x243C3C43);
  static const line2 = Color(0x143C3C43);
  static const fill = Color(0x2E787880); // 18% fill
  static const fill2 = Color(0x1C787880); // 11% fill (fields / subtle pills)
  static const fill3 = Color(0x0F787880); // 6% fill

  // ---------- Liquid Glass Tokens ----------
  static const glassBg = Color(0xB8FFFFFF); // 72% white frosted regular
  static const glassBgStrong = Color(0xD6FFFFFF); // 84% white frosted sheets
  static const glassBorder = Color(0xB8FFFFFF); // specular hairline rim
  static const glassHighlight = Color(0xEBFFFFFF); // top-edge sheen
  static const darkElevated = Color(0xFF1C1C1E);
  static const glassDarkBg = Color(0x991C1C1E);
  static const glassDarkBorder = Color(0x2EFFFFFF);
  static const glassDarkHighlight = Color(0x29FFFFFF);

  // ---------- Apple System Accents ----------
  static const accent = Color(0xFF007AFF); // icons, focus ring
  static const accentFill = Color(0xFF0071EC); // primary button / my bubble
  static const accentText = Color(0xFF0062CE); // blue text on light (>= 4.5:1)
  static const accentSoft = Color(0x1C007AFF);
  static const tint = accentSoft;

  // ---------- Semantic Status ----------
  static const ok = Color(0xFF34C759); // Apple green (switch / online dot)
  static const okFill = Color(0xFF167C36); // white text >= 5.2:1 AA
  static const iconMuted = Color(0xFF525257); // understated gray icon on light glass
  static const iconBadgeBg = Color(0xFFEAEAEF); // monochrome silver tile
  static const iconBadgeFg = Color(0xFF48484A);
  static const okText = Color(0xFF157332);
  static const okBg = Color(0x1F34C759);

  static const warn = Color(0xFFFF9500); // Apple orange
  static const warnText = Color(0xFF9A5A00);
  static const warnBg = Color(0x24FF9500);

  static const serious = Color(0xFFFF6B00);
  static const seriousText = Color(0xFF9A3412);
  static const seriousBg = Color(0x1FFF6B00);

  static const crit = Color(0xFFFF3B30); // Apple red (icons)
  static const redFill = Color(0xFFDE332A); // destructive button fill
  static const critText = Color(0xFFC4251D);
  static const critBg = Color(0x18FF3B30);

  static const info = Color(0xFF007AFF);
  static const infoText = Color(0xFF0062CE);
  static const infoBg = Color(0x1A007AFF);

  // ---------- Compatibility Neutral Aliases ----------
  static const slate50 = Color(0xFFF7F7FA);
  static const slate100 = Color(0xFFF2F2F7);
  static const slate200 = Color(0xFFE5E5EA);
  static const slate300 = Color(0xFFC7C7CC);
  static const slate400 = Color(0xFF8E8E93);
  static const slate500 = Color(0xFF636366);
  static const slate600 = Color(0xFF48484A);
  static const slate700 = Color(0xFF3A3A3C);
  static const slate800 = Color(0xFF2C2C2E);
  static const slate900 = Color(0xFF1C1C1E);
  static const slate950 = Color(0xFF0B0D14);

  static const primary = accentFill;
  static const primaryHover = Color(0xFF0063D1);
  static const onPrimary = Colors.white;

  // ---------- Layered Atmospheric Shadows ----------
  static const shadowColor1 = Color(0x0D0F1423); // .05
  static const shadowColor2 = Color(0x140F1423); // .08
  static const shadowColor3 = Color(0x260F1423); // .15

  static List<BoxShadow> get softShadow => const [
        BoxShadow(
          color: shadowColor1,
          blurRadius: 10,
          offset: Offset(0, 2),
        ),
        BoxShadow(
          color: Color(0x080F1423),
          blurRadius: 2,
          offset: Offset(0, 1),
        ),
      ];

  static List<BoxShadow> get cardShadow => softShadow;

  static List<BoxShadow> get dockShadow => const [
        BoxShadow(
          color: shadowColor2,
          blurRadius: 28,
          offset: Offset(0, 10),
        ),
        BoxShadow(
          color: shadowColor1,
          blurRadius: 4,
          offset: Offset(0, 1),
        ),
      ];

  static List<BoxShadow> get hoverShadow => dockShadow;
}

/// Global Theme: Crisp Apple HIG Light + Cupertino Spring Transitions
ThemeData buildAppTheme() {
  final scheme = ColorScheme.light(
    primary: AppColors.accentFill,
    onPrimary: Colors.white,
    primaryContainer: AppColors.accentSoft,
    onPrimaryContainer: AppColors.accentText,
    secondary: AppColors.slate600,
    onSecondary: Colors.white,
    secondaryContainer: AppColors.fill2,
    onSecondaryContainer: AppColors.ink,
    surface: AppColors.card,
    onSurface: AppColors.ink,
    surfaceContainerHighest: AppColors.fill2,
    onSurfaceVariant: AppColors.ink2,
    outline: AppColors.separator,
    outlineVariant: AppColors.line2,
    error: AppColors.redFill,
    onError: Colors.white,
    errorContainer: AppColors.critBg,
    onErrorContainer: AppColors.critText,
    shadow: AppColors.slate900,
    scrim: const Color(0x4D0F1420),
    surfaceTint: Colors.transparent,
  );

  OutlineInputBorder fieldBorder(Color color, {double width = 1.2}) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: width == 0
            ? BorderSide.none
            : BorderSide(color: color, width: width),
      );

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: AppColors.bg,
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: CupertinoPageTransitionsBuilder(),
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        TargetPlatform.windows: CupertinoPageTransitionsBuilder(),
        TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
      },
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      foregroundColor: AppColors.ink,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      titleTextStyle: TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.3,
        color: AppColors.ink,
      ),
      iconTheme: IconThemeData(color: AppColors.accentText, size: 22),
    ),
    textTheme: const TextTheme(
      titleLarge: TextStyle(
        fontSize: 24,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.4,
        color: AppColors.ink,
      ),
      titleMedium: TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.2,
        color: AppColors.ink,
      ),
      bodyLarge: TextStyle(fontSize: 15, height: 1.42, color: AppColors.ink),
      bodyMedium: TextStyle(fontSize: 14, height: 1.42, color: AppColors.ink2),
      bodySmall: TextStyle(fontSize: 12, color: AppColors.slate500),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.fill2,
      hintStyle: const TextStyle(fontSize: 15, color: Color(0x8A3C3C43)),
      labelStyle: const TextStyle(fontSize: 14, color: AppColors.ink2),
      floatingLabelStyle: const TextStyle(
        fontSize: 13,
        color: AppColors.accentText,
        fontWeight: FontWeight.w600,
      ),
      contentPadding:
          const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: fieldBorder(Colors.transparent, width: 0),
      enabledBorder: fieldBorder(Colors.transparent, width: 0),
      focusedBorder: fieldBorder(AppColors.accent, width: 1.6),
      errorBorder: fieldBorder(AppColors.crit, width: 1.2),
      focusedErrorBorder: fieldBorder(AppColors.crit, width: 1.6),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: AppColors.accentFill,
        foregroundColor: Colors.white,
        disabledBackgroundColor: AppColors.slate200,
        disabledForegroundColor: AppColors.slate400,
        elevation: 0,
        minimumSize: const Size.fromHeight(48),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
        textStyle: const TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.2,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        backgroundColor: AppColors.fill2,
        foregroundColor: AppColors.accentText,
        side: BorderSide.none,
        minimumSize: const Size.fromHeight(46),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
        textStyle: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.1,
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: AppColors.accentText,
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(foregroundColor: AppColors.accentText),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: AppColors.accentFill,
      foregroundColor: Colors.white,
      elevation: 4,
      shape: CircleBorder(),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.all(Colors.white),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return AppColors.ok;
        return const Color(0xFFE9E9EB);
      }),
      trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return AppColors.accentFill;
        return Colors.transparent;
      }),
      checkColor: WidgetStateProperty.all(Colors.white),
      side: const BorderSide(color: AppColors.slate300, width: 1.5),
      shape: const CircleBorder(),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: AppColors.glassBgStrong,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: const BorderSide(color: AppColors.glassBorder, width: 0.6),
      ),
      titleTextStyle: const TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.2,
        color: AppColors.ink,
      ),
      contentTextStyle: const TextStyle(
        fontSize: 14,
        height: 1.48,
        color: AppColors.ink2,
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: const Color(0xEBFFFFFF),
      surfaceTintColor: Colors.transparent,
      elevation: 10,
      shadowColor: AppColors.shadowColor2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.glassBorder, width: 0.6),
      ),
      textStyle: const TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w500,
        color: AppColors.ink,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: const Color(0xE81C1C1E),
      contentTextStyle: const TextStyle(
        fontSize: 13.5,
        fontWeight: FontWeight.w500,
        color: Colors.white,
      ),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
    ),
    dividerTheme: const DividerThemeData(
      color: AppColors.separator,
      thickness: 0.5,
      space: 0.5,
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Colors.transparent,
      modalBackgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
    ),
    listTileTheme: const ListTileThemeData(
      iconColor: AppColors.accentText,
      textColor: AppColors.ink,
      subtitleTextStyle: TextStyle(fontSize: 12.5, color: AppColors.slate500),
    ),
    textSelectionTheme: const TextSelectionThemeData(
      cursorColor: AppColors.accent,
      selectionColor: Color(0x33007AFF),
      selectionHandleColor: AppColors.accent,
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: AppColors.accentFill,
      linearTrackColor: AppColors.fill2,
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStateProperty.all(AppColors.fill),
      radius: const Radius.circular(99),
      thickness: WidgetStateProperty.all(4),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: const Color(0xE61C1C1E),
        borderRadius: BorderRadius.circular(10),
      ),
      textStyle: const TextStyle(fontSize: 12, color: Colors.white),
    ),
  );
}
