import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models.dart';
import '../screens/image_preview_screen.dart';
import '../theme.dart';
import '../utils/format.dart';
import '../utils/ui.dart';
import 'app_avatar.dart';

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
    final time = message.createdAt == null ? '' : Fmt.clock(message.createdAt!);
    final isImage = message.kind == 'image';
    final failed = message.state == MessageState.failed;
    final foreground = mine ? AppColors.onPrimary : AppColors.ink;
    final iconColor = mine ? AppColors.onPrimary : AppColors.primary;
    final radius = BorderRadius.only(
      topLeft: const Radius.circular(20),
      topRight: const Radius.circular(20),
      bottomLeft: Radius.circular(!mine && tail ? 6 : 20),
      bottomRight: Radius.circular(mine && tail ? 6 : 20),
    );
    final Widget content;
    if (message.kind == 'file') {
      content = Row(mainAxisSize: MainAxisSize.min, children: [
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
      content = _buildImage();
    } else {
      content = Text(
        message.content,
        style: TextStyle(fontSize: 16, height: 1.4, color: foreground),
      );
    }

    final bubble = Container(
      constraints: BoxConstraints(
        maxWidth: (MediaQuery.sizeOf(context).width * 0.76)
            .clamp(0.0, 560.0)
            .toDouble(),
      ),
      padding: isImage
          ? EdgeInsets.zero
          : const EdgeInsets.symmetric(horizontal: 15, vertical: 9),
      decoration: BoxDecoration(
        color: isImage
            ? Colors.transparent
            : (mine ? AppColors.primary : AppColors.fill),
        borderRadius: radius,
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
                  ? AppAvatar(
                      name: message.senderName,
                      imageUrl: message.senderAvatar,
                      size: 32,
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
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: failed
                      ? onRetry
                      : (isImage
                          ? () => _openImage(context)
                          : message.kind == 'file'
                              ? onDownload
                              : null),
                  onLongPress: (!isImage && message.content.isNotEmpty)
                      ? () {
                          hapticLight();
                          _copyText(context);
                        }
                      : null,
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
        if (!showTime) {
          return const Text('已发送',
              style: TextStyle(fontSize: 11.5, color: AppColors.slate500));
        }
        return const Icon(Icons.check_rounded,
            size: 14, color: AppColors.slate500, semanticLabel: '已发送');
    }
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
