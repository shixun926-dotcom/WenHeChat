import 'package:flutter/material.dart';

/// 桌面和移动端共用的浅色界面色值。
class AppColors {
  AppColors._();

  // ---------- L1 中性色阶（Slate 11 档）----------
  static const slate50 = Color(0xFFF8FAFC);
  static const slate100 = Color(0xFFF1F5F9);
  static const slate200 = Color(0xFFE2E8F0);
  static const slate300 = Color(0xFFCBD5E1);
  static const slate400 = Color(0xFF94A3B8);
  static const slate500 = Color(0xFF666B78);
  static const slate600 = Color(0xFF475569);
  static const slate700 = Color(0xFF334155);
  static const slate800 = Color(0xFF1E293B);
  static const slate900 = Color(0xFF0F172A);
  static const slate950 = Color(0xFF0B1220);

  // ---------- 结构别名 ----------
  static const bg = Color(0xFFF5F6F9);
  static const card = Colors.white;
  static const line = Color(0xFFE4E5EB);
  static const line2 = Color(0xFFF0F2F7);
  static const ink = Color(0xFF1D1D22);
  static const ink2 = Color(0xFF4F5563);
  // 慎用：白底仅 3.19:1，不可承载必读内容
  static const ink3 = Color(0xFF8A90A0);

  // ---------- L2 语义色三件套 ----------
  static const ok = Color(0xFF12A150);
  static const okText = Color(0xFF0A7A3C);
  static const okBg = Color(0xFFE8F8EE);

  static const warn = Color(0xFFF59E0B);
  static const warnText = Color(0xFF9A6600);
  static const warnBg = Color(0xFFFEF4E2);

  static const serious = Color(0xFFF97316);
  static const seriousText = Color(0xFF9A3412);
  static const seriousBg = Color(0xFFFEF7EC);

  static const crit = Color(0xFFDC3545);
  static const critText = Color(0xFFB32430);
  static const critBg = Color(0xFFFDECEE);

  static const info = Color(0xFF4F6EF7);
  static const infoText = Color(0xFF3B57D6);
  static const infoBg = Color(0xFFEEF2FF);

  // ---------- L3 品牌与交互 ----------
  static const brand = Color(0xFFE63946);
  static const brandD = Color(0xFFC42532);
  static const primary = Color(0xFF076BDE);
  static const primaryHover = Color(0xFF005BC6);
  static const tint = Color(0xFFEAF3FF);
  static const fill = Color(0xFFEFF0F4);
  static const onPrimary = Colors.white;

  // ---------- 阴影（冷调近黑 rgba(20,24,40,α)，禁止纯黑）----------
  static const shadowColor1 = Color(0x0A141828); // .04
  static const shadowColor2 = Color(0x12141828); // .07
  static const shadowColor3 = Color(0x29141828); // .16
  static const focusRing = Color(0x2464748B); // rgba(100,116,139,.14)

  static List<BoxShadow> get cardShadow => [
        const BoxShadow(
          color: shadowColor1,
          blurRadius: 8,
          offset: Offset(0, 2),
        ),
      ];

  static List<BoxShadow> get hoverShadow => [
        const BoxShadow(
          color: shadowColor2,
          blurRadius: 20,
          offset: Offset(0, 6),
        ),
      ];
}

/// 使用系统字体和统一的蓝色交互反馈。
ThemeData buildAppTheme() {
  final base = ColorScheme.light();
  final scheme = base.copyWith(
    primary: AppColors.primary,
    onPrimary: AppColors.onPrimary,
    primaryContainer: AppColors.tint,
    onPrimaryContainer: AppColors.slate900,
    secondary: AppColors.slate600,
    onSecondary: Colors.white,
    secondaryContainer: AppColors.slate100,
    onSecondaryContainer: AppColors.slate800,
    tertiary: AppColors.slate500,
    onTertiary: Colors.white,
    tertiaryContainer: AppColors.slate100,
    onTertiaryContainer: AppColors.slate800,
    surface: AppColors.card,
    onSurface: AppColors.ink,
    surfaceContainerHighest: AppColors.slate50,
    onSurfaceVariant: AppColors.ink2,
    outline: AppColors.line,
    outlineVariant: AppColors.line2,
    error: AppColors.crit,
    onError: Colors.white,
    errorContainer: AppColors.critBg,
    onErrorContainer: AppColors.critText,
    shadow: AppColors.slate900,
    scrim: AppColors.slate900,
    inverseSurface: AppColors.slate900,
    onInverseSurface: AppColors.slate50,
    inversePrimary: AppColors.slate100,
    surfaceTint: Colors.transparent,
  );

  OutlineInputBorder inputBorder(Color color, {double width = 1}) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: color, width: width),
      );

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: AppColors.bg,
    appBarTheme: const AppBarTheme(
      backgroundColor: AppColors.card,
      foregroundColor: AppColors.ink,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      titleTextStyle: TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w700,
        color: AppColors.ink,
      ),
      iconTheme: IconThemeData(color: AppColors.primary, size: 24),
    ),
    textTheme: const TextTheme(
      titleLarge: TextStyle(
        fontSize: 22,
        fontWeight: FontWeight.w700,
        color: AppColors.ink,
      ),
      titleMedium: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: AppColors.ink,
      ),
      bodyLarge: TextStyle(fontSize: 16, color: AppColors.ink),
      bodyMedium: TextStyle(fontSize: 13, color: AppColors.ink2),
      bodySmall: TextStyle(fontSize: 12, color: AppColors.slate500),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.card,
      hintStyle: const TextStyle(fontSize: 15, color: AppColors.slate500),
      labelStyle: const TextStyle(fontSize: 13, color: AppColors.slate600),
      floatingLabelStyle: const TextStyle(
        fontSize: 13,
        color: AppColors.slate700,
        fontWeight: FontWeight.w600,
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      border: inputBorder(AppColors.line),
      enabledBorder: inputBorder(AppColors.line),
      focusedBorder: inputBorder(AppColors.primary, width: 1.3),
      errorBorder: inputBorder(AppColors.crit),
      focusedErrorBorder: inputBorder(AppColors.crit, width: 1.5),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: AppColors.primary,
        foregroundColor: AppColors.onPrimary,
        disabledBackgroundColor: AppColors.fill,
        disabledForegroundColor: AppColors.slate500,
        minimumSize: const Size.fromHeight(48),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
        textStyle: const TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: AppColors.primary,
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(foregroundColor: AppColors.primary),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: AppColors.primary,
      foregroundColor: AppColors.onPrimary,
      elevation: 2,
      shape: CircleBorder(),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return AppColors.primary;
        return AppColors.card;
      }),
      checkColor: WidgetStateProperty.all(Colors.white),
      side: const BorderSide(color: AppColors.slate400, width: 1.5),
      shape: const CircleBorder(),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: AppColors.slate900,
      contentTextStyle: const TextStyle(fontSize: 13, color: AppColors.slate50),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    ),
    dividerTheme: const DividerThemeData(
      color: AppColors.line,
      thickness: 0.6,
      space: 1,
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: AppColors.card,
      modalBackgroundColor: AppColors.card,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      clipBehavior: Clip.antiAlias,
    ),
    textSelectionTheme: const TextSelectionThemeData(
      cursorColor: AppColors.primary,
      selectionColor: Color(0x33076BDE),
      selectionHandleColor: AppColors.primary,
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: AppColors.primary,
      linearTrackColor: AppColors.slate100,
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        backgroundColor: AppColors.card,
        foregroundColor: AppColors.ink2,
        side: const BorderSide(color: AppColors.line),
        minimumSize: const Size.fromHeight(46),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
        textStyle: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStateProperty.all(AppColors.slate300),
      radius: const Radius.circular(4),
      thickness: WidgetStateProperty.all(4),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: AppColors.slate900,
        borderRadius: BorderRadius.circular(6),
      ),
      textStyle: const TextStyle(fontSize: 12, color: AppColors.slate50),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: AppColors.card,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      titleTextStyle: const TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w700,
        color: AppColors.ink,
      ),
      contentTextStyle: const TextStyle(
        fontSize: 13.5,
        height: 1.5,
        color: AppColors.ink2,
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return Colors.white;
        return AppColors.slate400;
      }),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return AppColors.primary;
        return AppColors.slate100;
      }),
      trackOutlineColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return AppColors.primary;
        return AppColors.slate300;
      }),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: AppColors.card,
      surfaceTintColor: Colors.transparent,
      elevation: 6,
      shadowColor: AppColors.shadowColor2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.line2),
      ),
      textStyle: const TextStyle(fontSize: 13.5, color: AppColors.ink),
    ),
    listTileTheme: const ListTileThemeData(
      iconColor: AppColors.slate600,
      textColor: AppColors.ink,
      subtitleTextStyle: TextStyle(fontSize: 12, color: AppColors.slate500),
    ),
  );
}
