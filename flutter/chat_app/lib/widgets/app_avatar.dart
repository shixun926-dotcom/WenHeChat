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

  static final RegExp _ossHost = RegExp(
    r'^https://[a-z0-9-]+\.oss-cn-beijing\.aliyuncs\.com/[^?]+$',
    caseSensitive: false,
  );

  /// 阿里云 OSS 头像自动请求 256px 缩略图，体积可由 700KB 降至 ~11KB。
  static String thumbnailUrl(String rawUrl) {
    final u = rawUrl.trim();
    if (u.isEmpty) return '';
    if (_ossHost.hasMatch(u)) {
      return '$u?x-oss-process=image/resize,m_fill,w_256,h_256/quality,q_82';
    }
    return u;
  }

  /// 后台预热一批头像缩略图到 Flutter 内存图片缓存。
  static void precacheAll(BuildContext context, Iterable<String?> urls) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final cachePx = (52 * dpr).round().clamp(64, 256);
    final seen = <String>{};
    for (final raw in urls) {
      final thumb = thumbnailUrl(raw ?? '');
      if (thumb.isEmpty || !seen.add(thumb)) continue;
      final provider = ResizeImage(
        NetworkImage(thumb),
        width: cachePx,
        height: cachePx,
      );
      precacheImage(provider, context, onError: (_, __) {});
    }
  }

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
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.36),
          width: 0.7,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x1A0F1423),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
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

    final url = thumbnailUrl(imageUrl ?? '');
    if (url.isEmpty) return fallback;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final cachePx = (size * dpr).round().clamp(64, 512);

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
              gaplessPlayback: true,
              cacheWidth: cachePx,
              cacheHeight: cachePx,
              frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
                if (wasSynchronouslyLoaded || frame != null) return child;
                return const SizedBox.shrink();
              },
              errorBuilder: (_, __, ___) => const SizedBox.shrink(),
            ),
          ],
        ),
      ),
    );
  }
}
