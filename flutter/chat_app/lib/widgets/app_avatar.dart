import 'package:flutter/material.dart';

// 与 Windows 客户端的头像渐变顺序一致。
const _tones = [
  [Color(0xFF80B8FF), Color(0xFF3877CF)],
  [Color(0xFFB3A4F6), Color(0xFF7061C6)],
  [Color(0xFF75D5C3), Color(0xFF238781)],
  [Color(0xFFFFB695), Color(0xFFD67159)],
  [Color(0xFFED9DB9), Color(0xFFC65A89)],
  [Color(0xFF90AFCD), Color(0xFF526D91)],
];

/// 统一的头像组件：优先展示网络头像，加载失败或缺失时按昵称生成渐变色头像。
class AppAvatar extends StatelessWidget {
  final String name;
  final String? imageUrl;
  final double size;
  final bool isGroup;

  const AppAvatar({
    super.key,
    required this.name,
    this.imageUrl,
    this.size = 44,
    this.isGroup = false,
  });

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(size * (isGroup ? 0.32 : 0.5));
    final label = name.trim().isEmpty ? '?' : name.trim();
    final tone = label.runes
        .fold<int>(0, (value, c) => (value * 31 + c) % _tones.length);
    final fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: _tones[tone]),
        borderRadius: radius,
      ),
      alignment: Alignment.center,
      child: isGroup
          ? Icon(
              Icons.people_alt_outlined,
              size: size * 0.58,
              color: Colors.white,
            )
          : Text(
              label.characters.first,
              textScaler: TextScaler.noScaling,
              maxLines: 1,
              style: TextStyle(
                fontSize: size * 0.38,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
    );

    final url = imageUrl?.trim() ?? '';
    if (url.isEmpty) return fallback;

    return ClipRRect(
      borderRadius: radius,
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          fit: StackFit.expand,
          children: [
            fallback,
            Image.network(
              url,
              fit: BoxFit.cover,
              frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
                if (wasSynchronouslyLoaded) return child;
                return AnimatedOpacity(
                  opacity: frame == null ? 0 : 1,
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOut,
                  child: child,
                );
              },
              errorBuilder: (_, __, ___) => const SizedBox.shrink(),
            ),
          ],
        ),
      ),
    );
  }
}
