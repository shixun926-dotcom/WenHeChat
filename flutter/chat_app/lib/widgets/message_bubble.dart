import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models.dart';
import '../screens/image_preview_screen.dart';
import '../theme.dart';
import '../utils/format.dart';
import '../utils/ui.dart';
import 'app_avatar.dart';
import 'liquid_glass.dart';

/// 单条消息气泡。
///
/// 单聊在顶栏标识对方，群聊为同一人连续发言保留头像列。
class MessageBubble extends StatelessWidget {
  final ChatMessage message;
  final bool mine;
  final bool group;
  final bool showAvatar;
  final bool showName;
  final bool showTime;
  final bool tail;
  final VoidCallback? onRetry;
  final VoidCallback? onDownload;
  final VoidCallback? onAvatarTap;
  final VoidCallback? onActionMenu;
  final VoidCallback? onReplyTap;
  final VoidCallback? onReceiptTap;
  final String? readLabel;
  final bool readDone;
  final bool highlighted;

  const MessageBubble({
    super.key,
    required this.message,
    required this.mine,
    this.group = false,
    this.showAvatar = true,
    this.showName = false,
    this.showTime = true,
    this.tail = true,
    this.onRetry,
    this.onDownload,
    this.onAvatarTap,
    this.onActionMenu,
    this.onReplyTap,
    this.onReceiptTap,
    this.readLabel,
    this.readDone = false,
    this.highlighted = false,
  });

  String get _imageTag =>
      'chat-image-${message.clientMsgId.isNotEmpty ? message.clientMsgId : message.id}';

  Future<void> _copyText(BuildContext context) async {
    if (message.content.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: message.content));
    if (context.mounted) showAppSnack(context, '已复制消息内容');
  }

  void _openImage(BuildContext context) {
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

  @override
  Widget build(BuildContext context) {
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
    final isImage = message.kind == 'image';
    final hasReply = message.replyTo != null;
    final pureImage = isImage && !hasReply;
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

    final bubble = AnimatedContainer(
      duration: const Duration(milliseconds: 260),
      constraints: BoxConstraints(
        maxWidth: (MediaQuery.sizeOf(context).width * 0.76)
            .clamp(0.0, 560.0)
            .toDouble(),
      ),
      padding: pureImage
          ? EdgeInsets.zero
          : (isImage
              ? const EdgeInsets.fromLTRB(8, 8, 8, 8)
              : const EdgeInsets.symmetric(horizontal: 15, vertical: 10)),
      decoration: BoxDecoration(
        color: pureImage
            ? Colors.transparent
            : (mine ? null : AppColors.card),
        gradient: !pureImage && mine
            ? const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [AppColors.accent, AppColors.accentFill],
              )
            : null,
        borderRadius: radius,
        border: highlighted
            ? Border.all(color: AppColors.accent, width: 2.0)
            : (pureImage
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
            : (pureImage
                ? AppColors.softShadow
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
        left: 16,
        right: 16,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment:
            mine ? MainAxisAlignment.end : MainAxisAlignment.start,
        children: [
          if (!mine && group) ...[
            SizedBox(
              width: 32,
              height: 32,
              child: showAvatar
                  ? SpringTap(
                      onTap: onAvatarTap,
                      pressedScale: 0.90,
                      haptic: true,
                      child: AppAvatar(
                        name: message.senderName,
                        imageUrl: message.senderAvatar,
                        size: 32,
                      ),
                    )
                  : null,
            ),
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
                          ? () => _openImage(context)
                          : message.kind == 'file'
                              ? onDownload
                              : null),
                  onLongPress: onActionMenu != null
                      ? () {
                          hapticLight();
                          onActionMenu!();
                        }
                      : ((!isImage && message.content.isNotEmpty)
                          ? () {
                              hapticLight();
                              _copyText(context);
                            }
                          : null),
                  pressedScale: 0.96,
                  pressedOpacity: 0.92,
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 180),
                    opacity: message.state == MessageState.sending ? 0.72 : 1.0,
                    child: bubble,
                  ),
                ),
                if (showTime ||
                    (mine && tail) ||
                    message.state != MessageState.sent)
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
    final barColor = mine ? Colors.white.withValues(alpha: 0.78) : AppColors.accent;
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
                fontStyle: reply.recalled ? FontStyle.italic : FontStyle.normal,
                color: textColor,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildImage() {
    const width = 210.0;
    const maxHeight = 280.0;
    final url = (message.imageUrl ?? '').trim();

    Widget placeholder({bool spinner = false}) {
      return Container(
        width: width,
        height: 150,
        decoration: BoxDecoration(
          color: AppColors.slate100,
          borderRadius: BorderRadius.circular(18),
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

    Widget image;
    if (url.isEmpty) {
      image = placeholder(spinner: message.state == MessageState.sending);
    } else if (url.startsWith('http')) {
      image = Image.network(
        url,
        width: width,
        fit: BoxFit.cover,
        loadingBuilder: (context, child, progress) =>
            progress == null ? child : placeholder(spinner: true),
        errorBuilder: (_, __, ___) => placeholder(),
      );
    } else {
      // 本地待上传图片
      image = Image.file(
        File(url),
        width: width,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => placeholder(),
      );
    }

    final wrapped = ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: ConstrainedBox(
        constraints:
            const BoxConstraints(maxWidth: width, maxHeight: maxHeight),
        child: image,
      ),
    );

    if (message.state == MessageState.sent && url.startsWith('http')) {
      return Hero(tag: _imageTag, child: wrapped);
    }
    return wrapped;
  }
}
