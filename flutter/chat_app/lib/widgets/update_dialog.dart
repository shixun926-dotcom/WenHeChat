import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../chat_socket.dart';
import '../config.dart';
import '../models.dart';
import '../theme.dart';
import 'liquid_glass.dart';

Future<void> showUpdateDialog(
  BuildContext context, {
  required UpdateInfo info,
  required ChatSocket socket,
  required String proxy,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: !info.force,
    builder: (_) => _UpdateDialog(info: info, socket: socket, proxy: proxy),
  );
}

class _UpdateDialog extends StatefulWidget {
  final UpdateInfo info;
  final ChatSocket socket;
  final String proxy;

  const _UpdateDialog({
    required this.info,
    required this.socket,
    required this.proxy,
  });

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  StreamSubscription<int>? _progressSub;
  bool _busy = false;
  int _progress = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    _progressSub = widget.socket.updateProgress.listen((pct) {
      if (!mounted) return;
      setState(() => _progress = pct.clamp(0, 100));
    });
  }

  @override
  void dispose() {
    _progressSub?.cancel();
    super.dispose();
  }

  String _formatSize(int bytes) {
    if (bytes <= 0) return '';
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).round()} KB';
  }

  Future<void> _start({required bool useMirror}) async {
    final url = useMirror ? widget.info.mirrorUrl : widget.info.downloadUrl;
    if (url.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
      _progress = 0;
    });
    try {
      if (Platform.isIOS) {
        await ChatSocket.device.invokeMethod('openExternalUrl', url);
        if (mounted) Navigator.of(context).pop();
        return;
      }
      await ChatSocket.device.invokeMethod('downloadUpdate', {
        'url': url,
        'sha256': widget.info.sha256,
        'version': widget.info.latestVersion,
        'proxy': widget.proxy,
      });
      if (mounted) Navigator.of(context).pop();
    } on PlatformException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.message ?? '下载更新失败';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '下载更新失败，请检查网络或代理设置';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = _formatSize(widget.info.sizeBytes);
    final meta =
        '当前 v${AppConfig.version} → 最新 v${widget.info.latestVersion}${size.isEmpty ? '' : ' · $size'}';
    return PopScope(
      canPop: !widget.info.force && !_busy,
      child: Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        child: LiquidGlass(
          borderRadius: BorderRadius.circular(26),
          blur: 32,
          tint: AppColors.glassBgStrong,
          boxShadow: AppColors.dockShadow,
          padding: const EdgeInsets.fromLTRB(22, 22, 22, 16),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '发现新版本 v${widget.info.latestVersion}',
                  style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: 4),
                Text(meta,
                    style: const TextStyle(
                        fontSize: 12.5, color: AppColors.slate500)),
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.card,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AppColors.line2, width: 0.6),
                  ),
                  child: Text(
                    widget.info.releaseNotes.trim().isEmpty
                        ? '包含体验改进与问题修复。'
                        : widget.info.releaseNotes.trim(),
                    style: const TextStyle(
                        fontSize: 13.5, height: 1.5, color: AppColors.ink2),
                  ),
                ),
                if (_busy && !Platform.isIOS) ...[
                  const SizedBox(height: 14),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: LinearProgressIndicator(
                      minHeight: 6,
                      value: _progress > 0 ? _progress / 100 : null,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _progress >= 100
                        ? '校验通过，正在调起安装器…'
                        : '正在下载并校验安装包… $_progress%',
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.slate500),
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 10),
                  Text(_error!,
                      style: const TextStyle(
                          fontSize: 12.5, color: AppColors.critText)),
                ],
                const SizedBox(height: 18),
                Row(
                  children: [
                    if (!widget.info.force && !_busy)
                      SpringTap(
                        onTap: () => Navigator.of(context).pop(),
                        child: const Padding(
                          padding: EdgeInsets.symmetric(
                              horizontal: 10, vertical: 10),
                          child: Text(
                            '稍后提醒',
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w500,
                              color: AppColors.slate500,
                            ),
                          ),
                        ),
                      ),
                    const Spacer(),
                    if (widget.info.mirrorUrl.isNotEmpty) ...[
                      SpringTap(
                        onTap: _busy ? null : () => _start(useMirror: true),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 10),
                          decoration: BoxDecoration(
                            color: AppColors.fill2,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Text(
                            '备用镜像',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: AppColors.accentText,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    SpringTap(
                      onTap: _busy ? null : () => _start(useMirror: false),
                      haptic: true,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 18, vertical: 11),
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [AppColors.accent, AppColors.accentFill],
                          ),
                          borderRadius: BorderRadius.circular(13),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x380071EC),
                              blurRadius: 12,
                              offset: Offset(0, 4),
                            ),
                          ],
                        ),
                        child: Text(
                          Platform.isIOS ? '前往更新' : '下载并安装',
                          style: const TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
