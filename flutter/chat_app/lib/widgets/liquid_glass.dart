import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';

/// Apple Liquid Glass functional surface (informed by dickwu/apple-design-skill).
///
/// Only use on floating navigation bars, headers, composer docks, sheets, and
/// overlay controls — never on list rows or message content cards.
/// Automatically falls back to opaque elevated surface under highContrast or
/// disabled animations.
class LiquidGlass extends StatelessWidget {
  final Widget child;
  final BorderRadius borderRadius;
  final double blur;
  final Color? tint;
  final Color? borderColor;
  final Color? highlightColor;
  final bool dark;
  final bool showTopHighlight;
  final bool showBottomSeparator;
  final EdgeInsetsGeometry? padding;
  final List<BoxShadow>? boxShadow;

  const LiquidGlass({
    super.key,
    required this.child,
    this.borderRadius = BorderRadius.zero,
    this.blur = 24,
    this.tint,
    this.borderColor,
    this.highlightColor,
    this.dark = false,
    this.showTopHighlight = true,
    this.showBottomSeparator = false,
    this.padding,
    this.boxShadow,
  });

  @override
  Widget build(BuildContext context) {
    final highContrast = MediaQuery.highContrastOf(context);
    final fill = highContrast
        ? (dark ? AppColors.darkElevated : AppColors.bgElevated)
        : (tint ?? (dark ? AppColors.glassDarkBg : AppColors.glassBg));
    final border = borderColor ??
        (dark ? AppColors.glassDarkBorder : AppColors.glassBorder);
    final highlight = highlightColor ??
        (dark ? AppColors.glassDarkHighlight : AppColors.glassHighlight);

    final inner = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: borderRadius,
        border: showBottomSeparator
            ? Border(
                bottom: BorderSide(
                  color: dark ? AppColors.glassDarkBorder : AppColors.separator,
                  width: 0.5,
                ),
              )
            : Border.all(color: border, width: 0.6),
        gradient: showTopHighlight && !highContrast
            ? LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0.0, 0.22, 1.0],
                colors: [
                  highlight.withValues(alpha: dark ? 0.14 : 0.42),
                  fill,
                  fill,
                ],
              )
            : null,
      ),
      child: child,
    );

    final content = highContrast
        ? inner
        : BackdropFilter(
            filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
            child: inner,
          );

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: boxShadow,
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: content,
      ),
    );
  }
}

/// Tactile Apple-style spring press wrapper: instant compress on pointer down,
/// lively elastic rebound on release, interruptible, honors disableAnimations.
class SpringTap extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double pressedScale;
  final double pressedOpacity;
  final bool haptic;
  final BorderRadius? borderRadius;

  const SpringTap({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.pressedScale = 0.94,
    this.pressedOpacity = 0.86,
    this.haptic = false,
    this.borderRadius,
  });

  @override
  State<SpringTap> createState() => _SpringTapState();
}

class _SpringTapState extends State<SpringTap>
    with SingleTickerProviderStateMixin {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value) return;
    if (value && widget.haptic && widget.onTap != null) {
      HapticFeedback.lightImpact();
    }
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null || widget.onLongPress != null;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final duration = reduce
        ? Duration.zero
        : Duration(milliseconds: _pressed ? 90 : 280);
    final curve = _pressed ? Curves.easeOut : Curves.easeOutBack;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: enabled ? (_) => _setPressed(true) : null,
      onTapUp: enabled ? (_) => _setPressed(false) : null,
      onTapCancel: enabled ? () => _setPressed(false) : null,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: AnimatedScale(
        scale: _pressed ? widget.pressedScale : 1.0,
        duration: duration,
        curve: curve,
        child: AnimatedOpacity(
          opacity: _pressed ? widget.pressedOpacity : 1.0,
          duration: reduce ? Duration.zero : const Duration(milliseconds: 110),
          child: widget.child,
        ),
      ),
    );
  }
}

/// Circular floating glass icon button with Apple 44×44 touch target.
class GlassIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final Color? color;
  final bool dark;
  final double size;

  const GlassIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    this.onPressed,
    this.color,
    this.dark = false,
    this.size = 40,
  });

  @override
  Widget build(BuildContext context) {
    final disabled = onPressed == null;
    final iconColor = color ??
        (dark
            ? Colors.white
            : (disabled ? AppColors.label3 : AppColors.iconMuted));

    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        enabled: !disabled,
        child: SpringTap(
          onTap: onPressed,
          pressedScale: 0.90,
          haptic: true,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            child: Center(
              child: LiquidGlass(
                borderRadius: BorderRadius.circular(size / 2),
                blur: 20,
                dark: dark,
                tint: dark
                    ? const Color(0x551C1C1E)
                    : Colors.white.withValues(alpha: 0.72),
                boxShadow: dark
                    ? const [
                        BoxShadow(
                          color: Color(0x40000000),
                          blurRadius: 12,
                          offset: Offset(0, 3),
                        ),
                      ]
                    : AppColors.softShadow,
                child: SizedBox(
                  width: size,
                  height: size,
                  child: Icon(icon, size: 19, color: iconColor),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
