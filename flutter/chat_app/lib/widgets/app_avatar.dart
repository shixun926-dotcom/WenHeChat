import 'package:flutter/material.dart';

import '../models.dart';

// 与 Windows 客户端的头像渐变顺序一致。
const _tones = [
  [Color(0xFF80B8FF), Color(0xFF3877CF)],
  [Color(0xFFB3A4F6), Color(0xFF7061C6)],
  [Color(0xFF75D5C3), Color(0xFF238781)],
  [Color(0xFFFFB695), Color(0xFFD67159)],
  [Color(0xFFED9DB9), Color(0xFFC65A89)],
  [Color(0xFF90AFCD), Color(0xFF526D91)],
];

/// 统一的头像组件：
/// - 单人头像：优先展示网络头像，加载失败或缺失时按昵称生成渐变色头像；
/// - 群聊默认头像：参考微信 1~9 人九宫格成员头像拼图布局（浅灰圆角方底 + 居中排列成员小头像）。
class AppAvatar extends StatelessWidget {
  final String name;
  final String? imageUrl;
  final double size;
  final bool isGroup;
  final List<Member>? groupMembers;

  const AppAvatar({
    super.key,
    required this.name,
    this.imageUrl,
    this.size = 44,
    this.isGroup = false,
    this.groupMembers,
  });

  static final RegExp _ossHost = RegExp(
    r'^https://[a-z0-9-]+\.oss-cn-beijing\.aliyuncs\.com/[^?]+$',
    caseSensitive: false,
  );

  /// 微信标准 1~9 人群头像每行排版人数。
  static List<int> groupRowCounts(int count) {
    final n = count.clamp(0, 9);
    switch (n) {
      case 0:
        return const [];
      case 1:
        return const [1];
      case 2:
        return const [2];
      case 3:
        return const [1, 2];
      case 4:
        return const [2, 2];
      case 5:
        return const [2, 3];
      case 6:
        return const [3, 3];
      case 7:
        return const [1, 3, 3];
      case 8:
        return const [2, 3, 3];
      default:
        return const [3, 3, 3];
    }
  }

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

  Widget _buildMemberTile(
    BuildContext context,
    Member member,
    double tileSize,
    int cachePx,
  ) {
    final label = member.name.trim().isEmpty ? '?' : member.name.trim();
    final tone = label.runes
        .fold<int>(0, (value, c) => (value * 31 + c) % _tones.length);
    final tileRadius = BorderRadius.circular((tileSize * 0.14).clamp(1.5, 4.0));
    final fallback = Container(
      width: tileSize,
      height: tileSize,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: _tones[tone],
        ),
        borderRadius: tileRadius,
      ),
      alignment: Alignment.center,
      child: Text(
        label.characters.first,
        textScaler: TextScaler.noScaling,
        maxLines: 1,
        style: TextStyle(
          fontSize: (tileSize * 0.50).clamp(7.0, 18.0),
          fontWeight: FontWeight.w600,
          color: Colors.white,
          height: 1.0,
        ),
      ),
    );
    final url = thumbnailUrl(member.avatarUrl ?? '');
    if (url.isEmpty) return fallback;
    return ClipRRect(
      borderRadius: tileRadius,
      child: SizedBox(
        width: tileSize,
        height: tileSize,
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

  Widget _buildGroupCollage(BuildContext context, List<Member> members) {
    final picked = members.take(9).toList();
    final rows = groupRowCounts(picked.length);
    final cols = picked.length <= 1 ? 1 : (picked.length <= 4 ? 2 : 3);
    const borderW = 0.5;
    final pad = (size * 0.065).clamp(2.0, 5.0);
    final gap = (size * 0.045).clamp(1.5, 3.0);
    final inner = (size - borderW * 2 - pad * 2).clamp(8.0, size);
    final tileSize =
        ((inner - gap * (cols - 1)) / cols - 0.05).clamp(6.0, inner);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final cachePx = (tileSize * dpr).round().clamp(32, 160);
    final outerRadius = BorderRadius.circular((size * 0.16).clamp(5.0, 12.0));

    var cursor = 0;
    final rowWidgets = <Widget>[];
    for (var r = 0; r < rows.length; r++) {
      final countInRow = rows[r];
      final tiles = <Widget>[];
      for (var c = 0; c < countInRow; c++) {
        if (c > 0) tiles.add(SizedBox(width: gap));
        tiles.add(_buildMemberTile(context, picked[cursor++], tileSize, cachePx));
      }
      if (r > 0) rowWidgets.add(SizedBox(height: gap));
      rowWidgets.add(
        Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: tiles,
        ),
      );
    }

    return Container(
      key: ValueKey('wx-group-avatar-${picked.length}'),
      width: size,
      height: size,
      padding: EdgeInsets.all(pad),
      decoration: BoxDecoration(
        color: const Color(0xFFDDDFE2),
        borderRadius: outerRadius,
        border: Border.all(
          color: const Color(0x120F1423),
          width: 0.5,
        ),
      ),
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: rowWidgets,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final url = thumbnailUrl(imageUrl ?? '');
    if (isGroup && url.isEmpty && (groupMembers?.isNotEmpty ?? false)) {
      return _buildGroupCollage(context, groupMembers!);
    }

    final radius = BorderRadius.circular(size * (isGroup ? 0.18 : 0.5));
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
