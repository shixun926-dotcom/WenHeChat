/// 扫一扫二维码协议解析器（为后续 PC/Web 扫码登录、群聊名片、好友名片与普通链接提供统一路由）。
enum QrActionKind { login, group, user, url, text }

class QrScanPayload {
  final QrActionKind kind;
  final String raw;
  final String? loginToken;
  final String? loginDevice;
  final int? groupId;
  final String? userKey;

  const QrScanPayload({
    required this.kind,
    required this.raw,
    this.loginToken,
    this.loginDevice,
    this.groupId,
    this.userKey,
  });

  static QrScanPayload parse(String rawInput) {
    final raw = rawInput.trim();
    if (raw.isEmpty) {
      return const QrScanPayload(kind: QrActionKind.text, raw: '');
    }
    final uri = Uri.tryParse(raw);
    if (uri != null && uri.scheme.toLowerCase() == 'wenhechat') {
      final host = uri.host.toLowerCase();
      final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
      if (host == 'login' || host == 'qr-login') {
        final tok = uri.queryParameters['token'] ??
            uri.queryParameters['code'] ??
            uri.queryParameters['sid'] ??
            (segs.isNotEmpty ? segs.first : '');
        final dev = uri.queryParameters['device'] ??
            uri.queryParameters['platform'] ??
            '桌面端 / 网页端';
        return QrScanPayload(
          kind: QrActionKind.login,
          raw: raw,
          loginToken: tok,
          loginDevice: dev,
        );
      }
      if (host == 'group' && segs.isNotEmpty) {
        final gid = int.tryParse(segs.first);
        if (gid != null && gid > 0) {
          return QrScanPayload(
            kind: QrActionKind.group,
            raw: raw,
            groupId: gid,
          );
        }
      }
      if (host == 'user' && segs.isNotEmpty) {
        return QrScanPayload(
          kind: QrActionKind.user,
          raw: raw,
          userKey: segs.first,
        );
      }
    }

    if (uri != null &&
        (uri.scheme.toLowerCase() == 'https' ||
            uri.scheme.toLowerCase() == 'http')) {
      final path = uri.path.toLowerCase();
      if (uri.host.toLowerCase().endsWith('wenheblue.cn') &&
          (path.contains('qr-login') || path.contains('scan-login'))) {
        final tok = uri.queryParameters['token'] ??
            uri.queryParameters['code'] ??
            uri.queryParameters['sid'] ??
            '';
        return QrScanPayload(
          kind: QrActionKind.login,
          raw: raw,
          loginToken: tok,
          loginDevice: uri.queryParameters['device'] ?? 'WenHeChat 网页/桌面端',
        );
      }
      return QrScanPayload(kind: QrActionKind.url, raw: raw);
    }

    if (RegExp(r'^WH-[A-Z0-9]{6,16}$', caseSensitive: false).hasMatch(raw)) {
      return QrScanPayload(
        kind: QrActionKind.user,
        raw: raw,
        userKey: raw.toUpperCase(),
      );
    }

    return QrScanPayload(kind: QrActionKind.text, raw: raw);
  }
}
