import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../chat_socket.dart';
import '../models.dart';
import '../screens/image_preview_screen.dart';
import '../theme.dart';
import '../utils/format.dart';
import '../utils/ui.dart';
import 'app_avatar.dart';
import 'liquid_glass.dart';

/// 单条消息气泡。
///
/// 单聊与群聊均在左右两侧展示发送者与本人头像（微信风格），连续发言保留头像列对齐。
class MessageBubble extends StatelessWidget {
  final ChatMessage message;
  final bool mine;
  final bool group;
  final bool showAvatar;
  final bool showName;
  final bool showTime;
  final bool tail;
  final String? avatarUrlOverride;
  final String? avatarNameOverride;
  final VoidCallback? onRetry;
  final VoidCallback? onDownload;
  final VoidCallback? onImageTap;
  final VoidCallback? onVideoTap;
  final VoidCallback? onVoiceTap;
  final bool voicePlaying;
  final VoidCallback? onAvatarTap;
  final VoidCallback? onActionMenu;
  final VoidCallback? onReplyTap;
  final VoidCallback? onReceiptTap;
  final String? readLabel;
  final bool readDone;
  final bool highlighted;
  final ApiClient? api;
  final String? serverBaseUrl;
  final Map<String, String>? authHeaders;
  final double? uploadProgress;
  final String? localVideoThumbPath;
  final double? localVideoAspectRatio;

  const MessageBubble({
    super.key,
    required this.message,
    required this.mine,
    this.group = false,
    this.showAvatar = true,
    this.showName = false,
    this.showTime = true,
    this.tail = true,
    this.avatarUrlOverride,
    this.avatarNameOverride,
    this.onRetry,
    this.onDownload,
    this.onImageTap,
    this.onVideoTap,
    this.onVoiceTap,
    this.voicePlaying = false,
    this.onAvatarTap,
    this.onActionMenu,
    this.onReplyTap,
    this.onReceiptTap,
    this.readLabel,
    this.readDone = false,
    this.highlighted = false,
    this.api,
    this.serverBaseUrl,
    this.authHeaders,
    this.uploadProgress,
    this.localVideoThumbPath,
    this.localVideoAspectRatio,
  });

  String get _imageTag =>
      'chat-image-${message.clientMsgId.isNotEmpty ? message.clientMsgId : message.id}';

  Future<void> _copyText(BuildContext context) async {
    if (message.content.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: message.content));
    if (context.mounted) showAppSnack(context, '已复制消息内容');
  }

  Map<String, String> get _effectiveAuthHeaders =>
      authHeaders ?? api?.authHeaders ?? const {};

  String _resolveMediaUrl(String? raw) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return '';
    if (s.startsWith('http://') || s.startsWith('https://')) return s;
    if (api != null) return api!.resolveUrl(s);
    final base = (serverBaseUrl ?? '').replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) return s;
    return s.startsWith('/') ? '$base$s' : '$base/$s';
  }

  void _openImage(BuildContext context) {
    final asset = message.imageAsset;
    if (asset != null) {
      final previewUrl =
          _resolveMediaUrl(asset.previewUrl ?? '/api/images/${asset.imageId}/preview');
      final thumbUrl =
          _resolveMediaUrl(asset.thumbnailUrl ?? '/api/images/${asset.imageId}/thumbnail');
      if (!previewUrl.startsWith('http')) return;
      Navigator.of(context).push(
        PageRouteBuilder(
          pageBuilder: (_, __, ___) => ImagePreviewScreen(
            url: previewUrl,
            heroTag: _imageTag,
            imageAsset: asset,
            thumbnailUrl: thumbUrl,
            authHeaders: _effectiveAuthHeaders,
            api: api,
            serverBaseUrl: serverBaseUrl ?? api?.baseUrl,
          ),
          transitionsBuilder: (_, animation, __, child) =>
              FadeTransition(opacity: animation, child: child),
          transitionDuration: const Duration(milliseconds: 180),
          reverseTransitionDuration: const Duration(milliseconds: 140),
        ),
      );
      return;
    }
    final url = (message.imageUrl ?? '').trim();
    if (!url.startsWith('http')) return;
    Navigator.of(context).push(
      PageRouteBuilder(
        pageBuilder: (_, __, ___) =>
            ImagePreviewScreen(url: url, heroTag: _imageTag),
        transitionsBuilder: (_, animation, __, child) =>
            FadeTransition(opacity: animation, child: child),
        transitionDuration: const Duration(milliseconds: 180),
        reverseTransitionDuration: const Duration(milliseconds: 140),
      ),
    );
  }

  Widget _buildVoice(Color foreground) {
    final sec = (int.tryParse(message.content.trim()) ?? 1).clamp(1, 60);
    final width = (64.0 + sec * 2.5).clamp(72.0, 196.0);
    final wave = _VoiceWaveIcon(
      color: foreground,
      playing: voicePlaying,
      pointLeft: mine,
    );
    final label = Text(
      '$sec"',
      style: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w500,
        color: foreground,
      ),
    );
    return SizedBox(
      width: width,
      child: Row(
        mainAxisAlignment:
            mine ? MainAxisAlignment.end : MainAxisAlignment.start,
        children: mine
            ? [
                if (message.state == MessageState.sending) ...[
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: foreground.withValues(alpha: 0.85),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                label,
                const SizedBox(width: 8),
                wave,
              ]
            : [
                wave,
                const SizedBox(width: 8),
                label,
              ],
      ),
    );
  }

  Widget _buildAvatarSlot() {
    final displayName = (avatarNameOverride?.trim().isNotEmpty ?? false)
        ? avatarNameOverride!.trim()
        : (message.senderName.isEmpty ? (mine ? '我' : '?') : message.senderName);
    final displayUrl = (avatarUrlOverride?.trim().isNotEmpty ?? false)
        ? avatarUrlOverride!.trim()
        : message.senderAvatar;
    return SizedBox(
      width: 34,
      height: 34,
      child: showAvatar
          ? SpringTap(
              onTap: onAvatarTap,
              pressedScale: 0.90,
              haptic: true,
              child: AppAvatar(
                name: displayName,
                imageUrl: displayUrl,
                size: 34,
              ),
            )
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (message.kind == 'system') {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 20),
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            decoration: BoxDecoration(
              color: AppColors.fill2,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              message.content.isEmpty ? '系统通知' : message.content,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, color: AppColors.slate500),
            ),
          ),
        ),
      );
    }

    if (message.recalled) {
      final label = mine
          ? '你撤回了一条消息'
          : '${message.senderName.isEmpty ? '对方' : message.senderName} 撤回了一条消息';
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 20),
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            decoration: BoxDecoration(
              color: AppColors.fill2,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              label,
              style: const TextStyle(fontSize: 12, color: AppColors.slate500),
            ),
          ),
        ),
      );
    }

    final time = message.createdAt == null ? '' : Fmt.clock(message.createdAt!);
    final isSticker = message.kind == 'sticker';
    final isImage = message.kind == 'image' || isSticker;
    final isVideo = message.kind == 'video';
    final isVoice = message.kind == 'voice';
    final isMedia = isImage || isVideo;
    final hasReply = message.replyTo != null;
    final pureMedia = isMedia && !hasReply;
    final failed = message.state == MessageState.failed;
    final foreground = mine ? AppColors.onPrimary : AppColors.ink;
    final iconColor = mine ? AppColors.onPrimary : AppColors.iconMuted;
    final radius = BorderRadius.only(
      topLeft: const Radius.circular(20),
      topRight: const Radius.circular(20),
      bottomLeft: Radius.circular(!mine && tail ? 6 : 20),
      bottomRight: Radius.circular(mine && tail ? 6 : 20),
    );
    final Widget body;
    if (message.kind == 'file') {
      body = Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.insert_drive_file_outlined, size: 26, color: iconColor),
        const SizedBox(width: 10),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(message.content,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 15, color: foreground)),
              if (message.state == MessageState.sent)
                Text('另存为',
                    style: TextStyle(
                        fontSize: 12,
                        color: mine ? Colors.white : AppColors.slate500)),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Icon(Icons.arrow_downward_rounded, size: 18, color: iconColor),
      ]);
    } else if (isImage) {
      body = _buildImage();
    } else if (isVideo) {
      body = _buildVideo();
    } else if (isVoice) {
      body = _buildVoice(foreground);
    } else {
      body = Text(
        message.content,
        style: TextStyle(fontSize: 16, height: 1.4, color: foreground),
      );
    }

    final Widget content = hasReply
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildReplyBlock(message.replyTo!),
              const SizedBox(height: 6),
              body,
            ],
          )
        : body;

    final maxBubbleW = (MediaQuery.sizeOf(context).width - 118)
        .clamp(150.0, 520.0)
        .toDouble();

    final bubble = AnimatedContainer(
      duration: const Duration(milliseconds: 260),
      constraints: BoxConstraints(maxWidth: maxBubbleW),
      padding: pureMedia
          ? EdgeInsets.zero
          : (isMedia
              ? const EdgeInsets.fromLTRB(8, 8, 8, 8)
              : const EdgeInsets.symmetric(horizontal: 15, vertical: 10)),
      decoration: BoxDecoration(
        color: pureMedia
            ? Colors.transparent
            : (mine ? null : AppColors.card),
        gradient: !pureMedia && mine
            ? const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [AppColors.accent, AppColors.accentFill],
              )
            : null,
        borderRadius: radius,
        border: highlighted
            ? Border.all(color: AppColors.accent, width: 2.0)
            : (pureMedia
                ? null
                : Border.all(
                    color: mine
                        ? Colors.white.withValues(alpha: 0.22)
                        : AppColors.line2,
                    width: 0.6,
                  )),
        boxShadow: highlighted
            ? const [
                BoxShadow(
                  color: Color(0x52007AFF),
                  blurRadius: 16,
                  spreadRadius: 1,
                ),
              ]
            : (pureMedia
                ? (isSticker ? null : AppColors.softShadow)
                : (mine
                    ? const [
                        BoxShadow(
                          color: Color(0x300071EC),
                          blurRadius: 12,
                          offset: Offset(0, 3),
                        ),
                      ]
                    : AppColors.softShadow)),
      ),
      child: content,
    );

    return Padding(
      padding: EdgeInsets.only(
        top: showName ? 6 : 2,
        bottom: tail ? 10 : 2,
        left: 12,
        right: 12,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment:
            mine ? MainAxisAlignment.end : MainAxisAlignment.start,
        children: [
          if (!mine) ...[
            _buildAvatarSlot(),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Column(
              crossAxisAlignment:
                  mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                if (showName && message.senderName.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 2, bottom: 4),
                    child: Text(
                      message.senderName,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: AppColors.slate600,
                      ),
                    ),
                  ),
                SpringTap(
                  onTap: failed
                      ? onRetry
                      : (isImage
                          ? () {
                              if (onImageTap != null) {
                                onImageTap!();
                              } else {
                                _openImage(context);
                              }
                            }
                          : isVideo
                              ? onVideoTap
                              : isVoice
                                  ? onVoiceTap
                                  : message.kind == 'file'
                                      ? onDownload
                                      : null),
                  onLongPress: onActionMenu != null
                      ? () {
                          hapticLight();
                          onActionMenu!();
                        }
                      : ((!isMedia && message.content.isNotEmpty)
                          ? () {
                              hapticLight();
                              _copyText(context);
                            }
                          : null),
                  pressedScale: 0.96,
                  pressedOpacity: 0.92,
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 180),
                    opacity: (message.state == MessageState.sending && !isMedia)
                        ? 0.78
                        : 1.0,
                    child: bubble,
                  ),
                ),
                if (!(isMedia &&
                        !isSticker &&
                        message.state == MessageState.sending) &&
                    (showTime ||
                        (mine && tail) ||
                        message.state != MessageState.sent))
                  Padding(
                    padding: const EdgeInsets.only(top: 4, left: 2, right: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (showTime)
                          Text(
                            time,
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: AppColors.slate500,
                            ),
                          ),
                        if (mine) ...[
                          if (showTime) const SizedBox(width: 6),
                          Flexible(child: _buildMineState()),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ),
          if (mine) ...[
            const SizedBox(width: 8),
            _buildAvatarSlot(),
          ],
        ],
      ),
    );
  }

  Widget _buildMineState() {
    switch (message.state) {
      case MessageState.sending:
        return const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 9,
              height: 9,
              child: CircularProgressIndicator(
                strokeWidth: 1.4,
                color: AppColors.slate500,
              ),
            ),
            SizedBox(width: 4),
            Text(
              '发送中',
              style: TextStyle(fontSize: 11.5, color: AppColors.slate500),
            ),
          ],
        );
      case MessageState.failed:
        return const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 12, color: AppColors.crit),
            SizedBox(width: 3),
            Flexible(
                child: Text(
              '发送失败，点击重试',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: AppColors.critText,
              ),
            )),
          ],
        );
      case MessageState.sent:
        if (readLabel != null && readLabel!.isNotEmpty) {
          final color = readDone ? AppColors.accentText : AppColors.slate500;
          final widget = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                readDone ? Icons.done_all_rounded : Icons.check_rounded,
                size: 13.5,
                color: color,
              ),
              const SizedBox(width: 2.5),
              Text(
                readLabel!,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: readDone ? FontWeight.w600 : FontWeight.w400,
                  color: color,
                ),
              ),
            ],
          );
          if (onReceiptTap != null) {
            return GestureDetector(
              onTap: onReceiptTap,
              behavior: HitTestBehavior.opaque,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
                child: widget,
              ),
            );
          }
          return widget;
        }
        if (!showTime) {
          return const Text('已发送',
              style: TextStyle(fontSize: 11.5, color: AppColors.slate500));
        }
        return const Icon(Icons.check_rounded,
            size: 14, color: AppColors.slate500, semanticLabel: '已发送');
    }
  }

  Widget _buildReplyBlock(ReplyPreview reply) {
    final barColor =
        mine ? Colors.white.withValues(alpha: 0.78) : AppColors.accent;
    final bgColor =
        mine ? Colors.white.withValues(alpha: 0.16) : AppColors.fill2;
    final nameColor = mine ? Colors.white : AppColors.accentText;
    final textColor =
        mine ? Colors.white.withValues(alpha: 0.88) : AppColors.ink2;

    return GestureDetector(
      onTap: onReplyTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.fromLTRB(8, 5, 8, 5),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(10),
          border: Border(left: BorderSide(color: barColor, width: 2.5)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (reply.senderName.isNotEmpty)
              Text(
                reply.senderName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: nameColor,
                ),
              ),
            Text(
              reply.displayText,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                height: 1.32,
                fontStyle:
                    reply.recalled ? FontStyle.italic : FontStyle.normal,
                color: textColor,
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _formatVideoDuration(String raw) {
    final sec = int.tryParse(raw.trim()) ?? 0;
    if (sec <= 0) return '视频';
    final m = sec ~/ 60;
    final s = sec % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  Widget _buildVideo() {
    final url = (message.imageUrl ?? '').trim();
    return _VideoBubbleCard(
      url: url,
      durationLabel: _formatVideoDuration(message.content),
      sending: message.state == MessageState.sending,
      failed: message.state == MessageState.failed,
      uploadProgress: uploadProgress,
      initialThumbPath: localVideoThumbPath,
      aspectRatio: localVideoAspectRatio,
    );
  }

  Widget _buildImage() {
    final isSticker = message.kind == 'sticker';
    final maxWidth = isSticker ? 144.0 : 244.0;
    final maxHeight = isSticker ? 144.0 : 340.0;
    final asset = message.imageAsset;

    Widget placeholder({bool spinner = false, double? w, double? h}) {
      return Container(
        width: w ?? (isSticker ? 112 : 180),
        height: h ?? (isSticker ? 112 : 136),
        decoration: BoxDecoration(
          color: AppColors.slate100,
          borderRadius: BorderRadius.circular(isSticker ? 12 : 16),
        ),
        alignment: Alignment.center,
        child: spinner
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: AppColors.slate500,
                ),
              )
            : const Icon(
                Icons.image_outlined,
                size: 28,
                color: AppColors.slate400,
              ),
      );
    }

    // 新版分层高清图片：消息列表仅加载缩略图（带鉴权头与精确比例占位，避免布局跳动与浪费流量）
    if (asset != null && !isSticker) {
      final rawW = (asset.thumbnailWidth ?? asset.width).toDouble();
      final rawH = (asset.thumbnailHeight ?? asset.height).toDouble();
      final w = rawW > 0 ? rawW : 240.0;
      final h = rawH > 0 ? rawH : 180.0;
      final scale = (maxWidth / w).clamp(0.0, maxHeight / h).clamp(0.0, 1.0);
      final dw = (w * scale).clamp(84.0, maxWidth);
      final dh = (h * scale).clamp(64.0, maxHeight);
      final thumbUrl = _resolveMediaUrl(
        asset.thumbnailUrl ?? '/api/images/${asset.imageId}/thumbnail',
      );
      final headers = _effectiveAuthHeaders.isEmpty ? null : _effectiveAuthHeaders;

      final Widget thumbWidget = thumbUrl.startsWith('http')
          ? Image.network(
              thumbUrl,
              headers: headers,
              width: dw,
              height: dh,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.high,
              loadingBuilder: (context, child, progress) => progress == null
                  ? child
                  : placeholder(spinner: true, w: dw, h: dh),
              errorBuilder: (_, __, ___) => placeholder(w: dw, h: dh),
            )
          : placeholder(w: dw, h: dh);

      final wrapped = ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: SizedBox(
          width: dw,
          height: dh,
          child: Stack(
            fit: StackFit.expand,
            children: [
              thumbWidget,
              if (asset.originalAvailable)
                Positioned(
                  right: 7,
                  bottom: 7,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.62),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: const Text(
                      '原图',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
      if (message.state == MessageState.sent && thumbUrl.startsWith('http')) {
        return Hero(tag: _imageTag, child: wrapped);
      }
      return wrapped;
    }

    final url = (message.imageUrl ?? '').trim();
    Widget image;
    if (url.isEmpty) {
      image = placeholder(spinner: message.state == MessageState.sending);
    } else if (url.startsWith('http')) {
      image = Image.network(
        url,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.high,
        loadingBuilder: (context, child, progress) =>
            progress == null ? child : placeholder(spinner: true),
        errorBuilder: (_, __, ___) => placeholder(),
      );
    } else {
      image = Image.file(
        File(url),
        fit: BoxFit.contain,
        filterQuality: FilterQuality.high,
        errorBuilder: (_, __, ___) => placeholder(),
      );
    }

    final isSendingMedia = !isSticker && message.state == MessageState.sending;
    final isFailedMedia = !isSticker && message.state == MessageState.failed;
    final Widget contentWidget = (isSendingMedia || isFailedMedia)
        ? Stack(
            alignment: Alignment.center,
            children: [
              image,
              Positioned.fill(
                child: ColoredBox(
                  color: Colors.black
                      .withValues(alpha: isFailedMedia ? 0.42 : 0.28),
                ),
              ),
              if (isSendingMedia)
                _WeChatUploadRing(
                  progress: uploadProgress ?? 0.08,
                  size: 44,
                  strokeWidth: 3.2,
                  showPauseBars: false,
                )
              else
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: AppColors.redFill.withValues(alpha: 0.90),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.refresh_rounded,
                    color: Colors.white,
                    size: 22,
                  ),
                ),
            ],
          )
        : image;

    final wrapped = ClipRRect(
      borderRadius: BorderRadius.circular(isSticker ? 10 : 16),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight),
        child: contentWidget,
      ),
    );

    if (message.state == MessageState.sent && url.startsWith('http')) {
      return Hero(tag: _imageTag, child: wrapped);
    }
    return wrapped;
  }
}

/// 微信风格媒体上传进度环：半透明轨道 + 纯白顺时针进度弧；视频上传时中心显示双竖暂停符号。
class _WeChatUploadRing extends StatelessWidget {
  final double progress;
  final double size;
  final double strokeWidth;
  final bool showPauseBars;

  const _WeChatUploadRing({
    required this.progress,
    this.size = 44,
    this.strokeWidth = 3.2,
    this.showPauseBars = false,
  });

  @override
  Widget build(BuildContext context) {
    final target = progress.clamp(0.06, 1.0);
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: target),
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOut,
      builder: (_, value, __) => SizedBox(
        width: size,
        height: size,
        child: CustomPaint(
          key: ValueKey(showPauseBars ? 'wx-video-ring' : 'wx-image-ring'),
          painter: _WeChatRingPainter(
            progress: value,
            strokeWidth: strokeWidth,
            showPauseBars: showPauseBars,
          ),
        ),
      ),
    );
  }
}

class _WeChatRingPainter extends CustomPainter {
  final double progress;
  final double strokeWidth;
  final bool showPauseBars;

  const _WeChatRingPainter({
    required this.progress,
    required this.strokeWidth,
    required this.showPauseBars,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (math.min(size.width, size.height) - strokeWidth) / 2;

    if (showPauseBars) {
      // 视频上传圆环内层叠加极淡暗底，保证浅色画面下白色进度弧与暂停符号依然清晰
      final bgPaint = Paint()
        ..color = Colors.black.withValues(alpha: 0.24)
        ..style = PaintingStyle.fill;
      canvas.drawCircle(center, radius, bgPaint);
    }

    final trackPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.34)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..isAntiAlias = true;
    canvas.drawCircle(center, radius, trackPaint);

    final arcPaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;
    final sweep = 2 * math.pi * progress.clamp(0.06, 1.0);
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      sweep,
      false,
      arcPaint,
    );

    if (showPauseBars) {
      final barPaint = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;
      final barW = size.width * 0.072;
      final barH = size.height * 0.30;
      final gap = size.width * 0.11;
      final barR = Radius.circular(barW / 2);
      final leftRect = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(center.dx - gap / 2 - barW / 2, center.dy),
          width: barW,
          height: barH,
        ),
        barR,
      );
      final rightRect = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(center.dx + gap / 2 + barW / 2, center.dy),
          width: barW,
          height: barH,
        ),
        barR,
      );
      canvas.drawRRect(leftRect, barPaint);
      canvas.drawRRect(rightRect, barPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _WeChatRingPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.strokeWidth != strokeWidth ||
        oldDelegate.showPauseBars != showPauseBars;
  }
}

class _VideoBubbleCard extends StatefulWidget {
  final String url;
  final String durationLabel;
  final bool sending;
  final bool failed;
  final double? uploadProgress;
  final String? initialThumbPath;
  final double? aspectRatio;

  const _VideoBubbleCard({
    required this.url,
    required this.durationLabel,
    required this.sending,
    this.failed = false,
    this.uploadProgress,
    this.initialThumbPath,
    this.aspectRatio,
  });

  @override
  State<_VideoBubbleCard> createState() => _VideoBubbleCardState();
}

class _VideoBubbleCardState extends State<_VideoBubbleCard> {
  static final Map<String, String> _thumbCache = {};
  String? _thumbPath;

  @override
  void initState() {
    super.initState();
    final initThumb = widget.initialThumbPath;
    if (initThumb != null && initThumb.isNotEmpty && File(initThumb).existsSync()) {
      _thumbPath = initThumb;
      if (widget.url.isNotEmpty) _thumbCache[widget.url] = initThumb;
    } else {
      _loadThumb();
    }
  }

  @override
  void didUpdateWidget(covariant _VideoBubbleCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final initThumb = widget.initialThumbPath;
    if (initThumb != null &&
        initThumb.isNotEmpty &&
        _thumbPath != initThumb &&
        File(initThumb).existsSync()) {
      _thumbPath = initThumb;
      if (widget.url.isNotEmpty) _thumbCache[widget.url] = initThumb;
    } else if (oldWidget.url != widget.url) {
      _loadThumb();
    }
  }

  Future<void> _loadThumb() async {
    final u = widget.url;
    if (u.isEmpty) return;
    final cached = _thumbCache[u];
    if (cached != null && File(cached).existsSync()) {
      if (mounted) setState(() => _thumbPath = cached);
      return;
    }
    if (!Platform.isAndroid) return;
    try {
      final path = await ChatSocket.device
          .invokeMethod<String>('videoThumb', {'url': u});
      if (path != null && path.isNotEmpty && File(path).existsSync()) {
        _thumbCache[u] = path;
        if (mounted && widget.url == u) {
          setState(() => _thumbPath = path);
        }
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final hasThumb = _thumbPath != null && File(_thumbPath!).existsSync();
    final ratio = widget.aspectRatio;
    final double cardW;
    final double cardH;
    if (ratio != null && ratio > 0) {
      if (ratio < 0.85) {
        cardW = 156;
        cardH = (156 / ratio).clamp(180.0, 248.0);
      } else if (ratio > 1.15) {
        cardW = 224;
        cardH = (224 / ratio).clamp(126.0, 180.0);
      } else {
        cardW = 188;
        cardH = 188;
      }
    } else {
      cardW = 176;
      cardH = 220;
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Container(
        width: cardW,
        height: cardH,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF1F2430), Color(0xFF10131A)],
          ),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (hasThumb)
              Image.file(
                File(_thumbPath!),
                fit: BoxFit.cover,
                filterQuality: FilterQuality.high,
              ),
            Container(
              color: Colors.black.withValues(
                alpha: widget.failed ? 0.42 : (widget.sending ? 0.28 : 0.14),
              ),
            ),
            const Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 44,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0x00000000), Color(0x6B000000)],
                  ),
                ),
              ),
            ),
            Center(
              child: widget.sending
                  ? _WeChatUploadRing(
                      progress: widget.uploadProgress ?? 0.08,
                      size: 46,
                      strokeWidth: 3.0,
                      showPauseBars: true,
                    )
                  : widget.failed
                      ? Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: AppColors.redFill.withValues(alpha: 0.90),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.refresh_rounded,
                            color: Colors.white,
                            size: 24,
                          ),
                        )
                      : Container(
                          width: 46,
                          height: 46,
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.34),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.90),
                              width: 1.6,
                            ),
                          ),
                          child: const Icon(
                            Icons.play_arrow_rounded,
                            color: Colors.white,
                            size: 28,
                          ),
                        ),
            ),
            Positioned(
              right: 8,
              bottom: 6,
              child: Text(
                widget.durationLabel,
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                  color: Colors.white,
                  shadows: [
                    Shadow(
                      blurRadius: 4,
                      color: Color(0x99000000),
                      offset: Offset(0, 1),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 微信风格三段声波图标（播放语音时逐级亮起动画）。
class _VoiceWaveIcon extends StatefulWidget {
  final Color color;
  final bool playing;
  final bool pointLeft;

  const _VoiceWaveIcon({
    required this.color,
    required this.playing,
    required this.pointLeft,
  });

  @override
  State<_VoiceWaveIcon> createState() => _VoiceWaveIconState();
}

class _VoiceWaveIconState extends State<_VoiceWaveIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void initState() {
    super.initState();
    if (widget.playing) _ctrl.repeat();
  }

  @override
  void didUpdateWidget(covariant _VoiceWaveIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.playing && !_ctrl.isAnimating) {
      _ctrl.repeat();
    } else if (!widget.playing && _ctrl.isAnimating) {
      _ctrl.stop();
      _ctrl.value = 0;
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (_, __) {
        final step = widget.playing ? ((_ctrl.value * 3).floor() % 3) + 1 : 3;
        return CustomPaint(
          size: const Size(18, 18),
          painter: _VoiceWavePainter(
            color: widget.color,
            level: step,
            pointLeft: widget.pointLeft,
          ),
        );
      },
    );
  }
}

class _VoiceWavePainter extends CustomPainter {
  final Color color;
  final int level; // 1..3
  final bool pointLeft;

  const _VoiceWavePainter({
    required this.color,
    required this.level,
    required this.pointLeft,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final originX = pointLeft ? size.width - 3 : 3.0;
    final dotPaint = Paint()..color = color;
    canvas.drawCircle(Offset(originX, cy), 1.7, dotPaint);

    final arcPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.7
      ..strokeCap = StrokeCap.round;

    final startAngle = pointLeft ? (math.pi * 0.72) : (-math.pi * 0.28);
    const sweep = math.pi * 0.56;

    if (level >= 2) {
      canvas.drawArc(
        Rect.fromCircle(center: Offset(originX, cy), radius: 5.5),
        startAngle,
        sweep,
        false,
        arcPaint,
      );
    }
    if (level >= 3) {
      canvas.drawArc(
        Rect.fromCircle(center: Offset(originX, cy), radius: 9.5),
        startAngle,
        sweep,
        false,
        arcPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _VoiceWavePainter oldDelegate) =>
      oldDelegate.level != level ||
      oldDelegate.color != color ||
      oldDelegate.pointLeft != pointLeft;
}
