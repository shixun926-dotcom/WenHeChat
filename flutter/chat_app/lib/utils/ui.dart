import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/sheet_parts.dart';

/// Unified floating glass toast snackbar.
void showAppSnack(BuildContext context, String message) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message, textAlign: TextAlign.center),
        duration: const Duration(seconds: 2),
        margin: const EdgeInsets.fromLTRB(28, 0, 28, 22),
      ),
    );
}

void hapticLight() {
  HapticFeedback.lightImpact();
}

const SystemUiOverlayStyle lightStatusBarStyle = SystemUiOverlayStyle(
  statusBarColor: Colors.transparent,
  statusBarIconBrightness: Brightness.light,
  statusBarBrightness: Brightness.dark,
);

/// Standard Apple Liquid Glass bottom sheet container.
class AppSheet extends StatelessWidget {
  final Widget child;
  final double? heightFactor;

  const AppSheet({super.key, required this.child, this.heightFactor});

  @override
  Widget build(BuildContext context) {
    final height = heightFactor == null
        ? null
        : MediaQuery.sizeOf(context).height * heightFactor!;
    return LiquidGlass(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      blur: 32,
      tint: AppColors.glassBgStrong,
      boxShadow: const [
        BoxShadow(
          color: AppColors.shadowColor3,
          blurRadius: 48,
          offset: Offset(0, -8),
        ),
      ],
      child: SizedBox(
        height: height,
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: height == null ? MainAxisSize.min : MainAxisSize.max,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 10, bottom: 6),
                child: SheetHandle(),
              ),
              Flexible(child: child),
            ],
          ),
        ),
      ),
    );
  }
}
