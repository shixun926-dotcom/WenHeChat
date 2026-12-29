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

class _UpdateDialogState extends State<_UpdateDialog>
    with WidgetsBindingObserver {
  StreamSubscription<int>? _progressSub;
  StreamSubscription<Map<String, dynamic>>? _stateSub;
  bool _busy = false;
  bool _paused = false;
  bool _viaDm = false;
  bool _cached = false;
  bool _waitingPermission = false;
  bool _pendingAutoInstall = false;
  int _progress = 0;
  int _downloadedBytes = 0;
  int _totalBytes = 0;
  String? _error;
  String? _notice;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _progressSub = widget.socket.updateProgress.listen((pct) {
      if (!mounted) return;
      setState(() => _progress = pct.clamp(0, 100));
    });
    _stateSub = widget.socket.updateState.listen(_onNativeState);
    if (Platform.isAndroid) {
      unawaited(_syncState());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _progressSub?.cancel();
    _stateSub?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && Platform.isAndroid) {
      if (_waitingPermission || _pendingAutoInstall) {
        _waitingPermission = false;
        _pendingAutoInstall = false;
        unawaited(_installCached());
      } else {
        unawaited(_syncAndAutoResume());
      }
    }
  }

  Future<void> _syncAndAutoResume() async {
    await _syncState();
    // 若降级断点下载在后台暂停并保留了部分进度，回到前台后自动续传，无需手动重下
    if (mounted && _paused && !_viaDm && !_busy && !_cached) {
      await _start(useMirror: false);
    }
  }

  void _onNativeState(Map<String, dynamic> map) {
    if (!mounted) return;
    final ver = (map['version'] ?? '').toString();
    if (ver.isNotEmpty && ver != widget.info.latestVersion) return;
    final st = (map['state'] ?? '').toString();
    final pct = (map['progress'] as num?)?.toInt() ?? _progress;
    final dl = (map['downloadedBytes'] as num?)?.toInt();
    final tot = (map['totalBytes'] as num?)?.toInt();
    final viaDm = map['viaDm'] == true;
    final err = map['error'] as String?;

    if (st == 'downloading') {
      setState(() {
        _busy = true;
        _paused = false;
        _cached = false;
        _viaDm = viaDm;
        _progress = pct.clamp(0, 99);
        if (dl != null && dl >= 0) _downloadedBytes = dl;
        if (tot != null && tot > 0) _totalBytes = tot;
        _error = null;
        _notice = null;
      });
    } else if (st == 'paused') {
      setState(() {
        _busy = false;
        _paused = true;
        _cached = false;
        _viaDm = viaDm;
        _progress = pct.clamp(0, 99);
        if (dl != null && dl >= 0) _downloadedBytes = dl;
        if (tot != null && tot > 0) _totalBytes = tot;
        _error = (err != null && err.isNotEmpty) ? err : null;
      });
    } else if (st == 'ready') {
      setState(() {
        _busy = false;
        _paused = false;
        _cached = true;
        _progress = 100;
        if (dl != null && dl >= 0) _downloadedBytes = dl;
        if (tot != null && tot > 0) _totalBytes = tot;
        _error = null;
      });
      final resumed =
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
      if (resumed) {
        unawaited(_installCached());
      } else {
        _pendingAutoInstall = true;
      }
    } else if (st == 'error') {
      setState(() {
        _busy = false;
        _paused = false;
        if (dl != null && dl >= 0) _downloadedBytes = dl;
        if (tot != null && tot > 0) _totalBytes = tot;
        _error = (err != null && err.isNotEmpty) ? err : '下载更新失败，请点击重试';
      });
    } else if (st == 'idle') {
      setState(() {
        _busy = false;
        _paused = false;
      });
    }
  }

  Future<void> _syncState() async {
    try {
      final raw = await ChatSocket.device
          .invokeMapMethod<String, dynamic>('getUpdateState', {
        'version': widget.info.latestVersion,
        'sha256': widget.info.sha256,
      });
      if (!mounted || raw == null) return;
      final st = (raw['state'] ?? '').toString();
      final cached = raw['cached'] == true || st == 'ready';
      final ver = (raw['version'] ?? '').toString();
      final pct = (raw['progress'] as num?)?.toInt() ?? 0;
      final dl = (raw['downloadedBytes'] as num?)?.toInt() ?? 0;
      final tot = (raw['totalBytes'] as num?)?.toInt() ?? 0;
      final viaDm = raw['viaDm'] == true;
      final err = raw['error'] as String?;
      setState(() {
        _cached = cached;
        _viaDm = viaDm;
        if (dl >= 0) _downloadedBytes = dl;
        if (tot > 0) _totalBytes = tot;
        if (cached) {
          _busy = false;
          _paused = false;
          _progress = 100;
          _error = null;
        } else if (st == 'downloading' &&
            (ver.isEmpty || ver == widget.info.latestVersion)) {
          _busy = true;
          _paused = false;
          _progress = pct.clamp(0, 99);
          _error = null;
        } else if (st == 'paused' &&
            (ver.isEmpty || ver == widget.info.latestVersion)) {
          _busy = false;
          _paused = true;
          _progress = pct.clamp(0, 99);
          _error = (err != null && err.isNotEmpty) ? err : null;
        } else if (st == 'error') {
          _busy = false;
          _paused = false;
          _progress = pct.clamp(0, 99);
          _error = (err != null && err.isNotEmpty) ? err : null;
        } else {
          _busy = false;
          _paused = false;
        }
      });
    } catch (_) {}
  }

  Future<void> _installCached() async {
    try {
      final outcome = await ChatSocket.device.invokeMethod<String>(
        'installCachedUpdate',
        {
          'version': widget.info.latestVersion,
          'sha256': widget.info.sha256,
        },
      );
      if (!mounted) return;
      if (outcome == 'installing') {
        Navigator.of(context).pop();
      } else if (outcome == 'need_permission') {
        setState(() {
          _busy = false;
          _cached = true;
          _waitingPermission = true;
          _error = null;
          _notice = '请允许「安装未知应用」权限，返回后将自动继续安装';
        });
      } else if (outcome == 'missing') {
        setState(() {
          _cached = false;
          _waitingPermission = false;
          _notice = null;
        });
        await _start(useMirror: false);
      } else {
        setState(() {
          _busy = false;
          _error = '无法调起系统安装器，请重试';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '无法调起系统安装器，请重试';
        });
      }
    }
  }

  String _formatSize(int bytes) {
    if (bytes <= 0) return '';
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).round()} KB';
  }

  Future<void> _start({required bool useMirror}) async {
    if (Platform.isAndroid && _cached && !useMirror) {
      await _installCached();
      return;
    }
    final url = useMirror ? widget.info.mirrorUrl : widget.info.downloadUrl;
    if (url.isEmpty) return;
    final preferFallback = !useMirror && _paused && _viaDm;
    setState(() {
      _busy = true;
      _paused = false;
      _error = null;
      _notice = null;
      if (useMirror || _downloadedBytes <= 0) {
        _progress = 0;
      }
    });
    try {
      if (Platform.isIOS) {
        await ChatSocket.device.invokeMethod('openExternalUrl', url);
        if (mounted) Navigator.of(context).pop();
        return;
      }
      final outcome = await ChatSocket.device.invokeMethod<dynamic>(
        'downloadUpdate',
        {
          'url': url,
          'sha256': widget.info.sha256,
          'version': widget.info.latestVersion,
          'proxy': widget.proxy,
          'preferFallback': preferFallback,
        },
      );
      if (!mounted) return;
      if (outcome == 'installing' || outcome == true) {
        Navigator.of(context).pop();
      } else if (outcome == 'need_permission') {
        setState(() {
          _busy = false;
          _cached = true;
          _waitingPermission = true;
          _progress = 100;
          _notice = '请允许「安装未知应用」权限，返回后将自动继续安装';
        });
      } else if (outcome == 'downloading') {
        // 前台下载服务已启动，等待 updateState 流回报进度与完成事件
      } else if (outcome == 'install_error') {
        setState(() {
          _busy = false;
          _cached = true;
          _error = '无法调起系统安装器，请重试';
        });
      }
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

  String _progressSummary() {
    if (_progress >= 100) return '校验通过，正在调起安装器…';
    final total = _totalBytes > 0 ? _totalBytes : widget.info.sizeBytes;
    final bytesText = (_downloadedBytes > 0 && total > 0)
        ? '（${_formatSize(_downloadedBytes)} / ${_formatSize(total)}）'
        : (_downloadedBytes > 0 ? '（已下载 ${_formatSize(_downloadedBytes)}）' : '');
    if (_busy) {
      return '正在后台下载安装包… $_progress%$bytesText';
    }
    if (_viaDm) {
      return '等待网络恢复，系统将自动继续下载… $_progress%$bytesText';
    }
    return '下载已暂停，已保留进度 $_progress%$bytesText';
  }

  @override
  Widget build(BuildContext context) {
    final size = _formatSize(widget.info.sizeBytes);
    final meta =
        '当前 v${AppConfig.version} → 最新 v${widget.info.latestVersion}${size.isEmpty ? '' : ' · $size'}';
    final hasPartial = _paused || _downloadedBytes > 0;
    final primaryText = Platform.isIOS
        ? '前往更新'
        : (_cached
            ? '立即安装'
            : (_busy
                ? '下载中 $_progress%'
                : (hasPartial ? '继续下载' : '下载并安装')));

    return PopScope(
      canPop: !widget.info.force,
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
                if ((_busy || (_paused && (_progress > 0 || _downloadedBytes > 0))) &&
                    !Platform.isIOS) ...[
                  const SizedBox(height: 14),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: LinearProgressIndicator(
                      minHeight: 6,
                      value: _progress > 0 ? _progress / 100 : (_busy ? null : 0),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _progressSummary(),
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.slate500),
                  ),
                ] else if (_cached && !Platform.isIOS && _notice == null) ...[
                  const SizedBox(height: 12),
                  const Text(
                    '安装包已下载并校验通过',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.okText,
                    ),
                  ),
                ],
                if (_notice != null) ...[
                  const SizedBox(height: 10),
                  Text(_notice!,
                      style: const TextStyle(
                          fontSize: 12.5, color: AppColors.accentText)),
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
                    if (!widget.info.force)
                      SpringTap(
                        onTap: () => Navigator.of(context).pop(),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 10),
                          child: Text(
                            _busy ? '后台下载' : '稍后提醒',
                            style: const TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w500,
                              color: AppColors.slate500,
                            ),
                          ),
                        ),
                      ),
                    const Spacer(),
                    if (widget.info.mirrorUrl.isNotEmpty && !_cached) ...[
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
                          gradient: _busy
                              ? null
                              : const LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    AppColors.accent,
                                    AppColors.accentFill,
                                  ],
                                ),
                          color: _busy ? AppColors.fill : null,
                          borderRadius: BorderRadius.circular(13),
                          boxShadow: _busy
                              ? null
                              : const [
                                  BoxShadow(
                                    color: Color(0x380071EC),
                                    blurRadius: 12,
                                    offset: Offset(0, 4),
                                  ),
                                ],
                        ),
                        child: Text(
                          primaryText,
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: _busy ? AppColors.slate400 : Colors.white,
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
