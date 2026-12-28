import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../chat_socket.dart';
import '../config.dart';
import '../models.dart';
import '../theme.dart';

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
      child: AlertDialog(
        title: Text('发现新版本 v${widget.info.latestVersion}'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(meta,
                  style:
                      const TextStyle(fontSize: 12.5, color: AppColors.slate500)),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.slate50,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.line),
                ),
                child: Text(
                  widget.info.releaseNotes.trim().isEmpty
                      ? '包含体验改进与问题修复。'
                      : widget.info.releaseNotes.trim(),
                  style: const TextStyle(fontSize: 13, height: 1.5),
                ),
              ),
              if (_busy && !Platform.isIOS) ...[
                const SizedBox(height: 14),
                LinearProgressIndicator(value: _progress > 0 ? _progress / 100 : null),
                const SizedBox(height: 6),
                Text(
                  _progress >= 100
                      ? '校验通过，正在调起安装器…'
                      : '正在下载并校验安装包… $_progress%',
                  style: const TextStyle(fontSize: 12, color: AppColors.slate500),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!,
                    style:
                        const TextStyle(fontSize: 12, color: AppColors.critText)),
              ],
            ],
          ),
        ),
        actions: [
          if (!widget.info.force && !_busy)
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('稍后提醒'),
            ),
          if (widget.info.mirrorUrl.isNotEmpty)
            OutlinedButton(
              onPressed: _busy ? null : () => _start(useMirror: true),
              child: const Text('备用镜像'),
            ),
          FilledButton(
            onPressed: _busy ? null : () => _start(useMirror: false),
            child: Text(Platform.isIOS ? '前往更新' : '下载并安装'),
          ),
        ],
      ),
    );
  }
}
