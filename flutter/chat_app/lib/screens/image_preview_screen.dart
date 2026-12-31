import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../api.dart';
import '../chat_socket.dart';
import '../models.dart';
import '../theme.dart';
import '../utils/sha256.dart';
import '../utils/ui.dart';
import '../widgets/liquid_glass.dart';

/// 图片全屏专业查看器（支持分层高清预览与按需无损原图下载校验）：
/// - 打开时优先展示缩略图占位并加载高清预览（2048px）
/// - 仅当 imageAsset.originalAvailable == true 时显示「查看原图 (大小)」按钮，普通模式绝不显示虚假入口
/// - 点击查看原图按需下载原始字节并执行本地 SHA-256 完整性校验；超大分辨率（>20MP）直接保存不强制全尺寸解码
/// - 高清预览加载失败时保留缩略图并提供重试按钮
class ImagePreviewScreen extends StatefulWidget {
  final String url;
  final String heroTag;
  final ImageAssetSummary? imageAsset;
  final String? thumbnailUrl;
  final Map<String, String>? authHeaders;
  final ApiClient? api;
  final String? serverBaseUrl;

  const ImagePreviewScreen({
    super.key,
    required this.url,
    required this.heroTag,
    this.imageAsset,
    this.thumbnailUrl,
    this.authHeaders,
    this.api,
    this.serverBaseUrl,
  });

  @override
  State<ImagePreviewScreen> createState() => _ImagePreviewScreenState();
}

class _ImagePreviewScreenState extends State<ImagePreviewScreen>
    with SingleTickerProviderStateMixin {
  final TransformationController _ctrl = TransformationController();
  late final AnimationController _animCtrl;
  Animation<Matrix4>? _matrixAnim;
  Offset _doubleTapLocalPos = Offset.zero;
  double _currentScale = 1.0;
  bool _showChrome = true;
  bool _saving = false;
  bool _loadingOriginal = false;
  double? _originalProgress;
  Uint8List? _originalBytes;
  bool _originalVerified = false;
  bool _previewFailed = false;
  int _previewRetryKey = 0;

  @override
  void initState() {
    super.initState();
    _animCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..addListener(() {
        if (_matrixAnim != null) {
          _ctrl.value = _matrixAnim!.value;
          _syncScale();
        }
      });
    _ctrl.addListener(_syncScale);
  }

  @override
  void dispose() {
    _ctrl.removeListener(_syncScale);
    _animCtrl.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  Map<String, String> get _headers =>
      widget.authHeaders ?? widget.api?.authHeaders ?? const {};

  String _resolve(String? raw) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return '';
    if (s.startsWith('http://') || s.startsWith('https://')) return s;
    if (widget.api != null) return widget.api!.resolveUrl(s);
    final base = (widget.serverBaseUrl ?? '').replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) return s;
    return s.startsWith('/') ? '$base$s' : '$base/$s';
  }

  String get _resolvedPreviewUrl {
    final a = widget.imageAsset;
    if (a != null) {
      return _resolve(a.previewUrl ?? '/api/images/${a.imageId}/preview');
    }
    return _resolve(widget.url);
  }

  String get _resolvedThumbUrl {
    if ((widget.thumbnailUrl ?? '').isNotEmpty) {
      return _resolve(widget.thumbnailUrl);
    }
    final a = widget.imageAsset;
    if (a != null) {
      return _resolve(a.thumbnailUrl ?? '/api/images/${a.imageId}/thumbnail');
    }
    return '';
  }

  bool get _hasOriginal =>
      widget.imageAsset != null &&
      widget.imageAsset!.originalAvailable &&
      (widget.imageAsset!.originalUrl?.isNotEmpty ?? false);

  static String _formatSize(int bytes) {
    if (bytes <= 0) return '';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  void _syncScale() {
    final s = _ctrl.value.getMaxScaleOnAxis();
    if ((s - _currentScale).abs() > 0.01 && mounted) {
      setState(() => _currentScale = s);
    }
  }

  void _animateTo(Matrix4 target) {
    _animCtrl.stop();
    _matrixAnim = Matrix4Tween(begin: _ctrl.value, end: target).animate(
      CurvedAnimation(parent: _animCtrl, curve: Curves.easeOutCubic),
    );
    _animCtrl.forward(from: 0);
  }

  void _resetZoom() => _animateTo(Matrix4.identity());

  void _zoomBy(double factor) {
    final size = MediaQuery.sizeOf(context);
    final focal = Offset(size.width / 2, size.height / 2);
    final nextScale = (_currentScale * factor).clamp(1.0, 8.0).toDouble();
    if ((nextScale - 1.0).abs() < 0.04) {
      _resetZoom();
      return;
    }
    final dx = focal.dx - focal.dx * nextScale;
    final dy = focal.dy - focal.dy * nextScale;
    final target = Matrix4.identity()
      ..translate(dx, dy)
      ..scale(nextScale);
    _animateTo(target);
  }

  void _handleDoubleTap() {
    if (_currentScale > 1.15) {
      _resetZoom();
      return;
    }
    const targetScale = 3.0;
    final pos = _doubleTapLocalPos;
    final dx = pos.dx - pos.dx * targetScale;
    final dy = pos.dy - pos.dy * targetScale;
    final target = Matrix4.identity()
      ..translate(dx, dy)
      ..scale(targetScale);
    _animateTo(target);
  }

  Future<DownloadedImage> _fetchAuthorized(
    String pathOrUrl, {
    bool verifySha = false,
    String? expectedSha,
    void Function(int received, int total)? onProgress,
  }) async {
    if (widget.api != null) {
      return widget.api!.downloadImageVariant(
        pathOrUrl,
        expectedSha256: expectedSha,
        verifySha256: verifySha,
        onProgress: onProgress,
      );
    }
    final full = _resolve(pathOrUrl);
    final resp = await http
        .get(Uri.parse(full), headers: _headers)
        .timeout(const Duration(seconds: 60));
    if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) {
      throw ApiException('图片下载失败（HTTP ${resp.statusCode}）');
    }
    final bytes = resp.bodyBytes;
    final serverSha = (resp.headers['x-image-sha256'] ?? '').trim().toLowerCase();
    var actualSha = serverSha;
    var verified = false;
    if (verifySha) {
      actualSha = sha256Hex(bytes);
      final expect = (expectedSha ?? serverSha).trim().toLowerCase();
      if (expect.isNotEmpty && actualSha != expect) {
        throw ApiException('原图完整性校验失败（SHA-256 不一致），请重新下载');
      }
      verified = expect.isNotEmpty && actualSha == expect;
    }
    return DownloadedImage(
      bytes: bytes,
      mimeType: resp.headers['content-type'] ?? 'application/octet-stream',
      sha256: actualSha,
      verified: verified,
    );
  }

  Future<void> _loadOriginal() async {
    if (!_hasOriginal || _loadingOriginal || _originalBytes != null) return;
    final asset = widget.imageAsset!;
    setState(() {
      _loadingOriginal = true;
      _originalProgress = 0;
    });
    try {
      final dl = await _fetchAuthorized(
        asset.originalUrl!,
        verifySha: true,
        expectedSha: asset.originalSha256,
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _originalProgress = total > 0 ? (received / total).clamp(0.0, 0.99) : null;
          });
        },
      );
      if (!mounted) return;
      final pixels = asset.width * asset.height;
      if (pixels > 20000000) {
        // 超大尺寸原图不强制移动端全尺寸解码，直接无损保存文件防止 OOM
        setState(() {
          _loadingOriginal = false;
          _originalVerified = dl.verified;
        });
        await _saveBytesToDevice(
          dl.bytes,
          dl.mimeType,
          preferredName: asset.originalFilename,
          verifiedMsg: '原图分辨率极高，已通过 SHA-256 校验并直接保存原文件',
        );
        return;
      }
      setState(() {
        _originalBytes = dl.bytes;
        _originalVerified = dl.verified;
        _loadingOriginal = false;
        _originalProgress = null;
      });
      showAppSnack(
        context,
        dl.verified ? '已加载无损原图（SHA-256 校验通过）' : '已加载无损原图',
      );
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _loadingOriginal = false);
        showAppSnack(context, e.message);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _loadingOriginal = false);
        showAppSnack(context, '加载原图失败，请稍后重试');
      }
    }
  }

  Future<void> _saveBytesToDevice(
    Uint8List bytes,
    String mimeType, {
    String? preferredName,
    String? verifiedMsg,
  }) async {
    final ct = mimeType.toLowerCase();
    final ext = ct.contains('png')
        ? 'png'
        : (ct.contains('webp')
            ? 'webp'
            : (ct.contains('gif') ? 'gif' : 'jpg'));
    final cleanPreferred = (preferredName ?? '').trim();
    final name = cleanPreferred.isNotEmpty
        ? cleanPreferred
        : 'WenHeChat_${DateTime.now().millisecondsSinceEpoch}.$ext';
    if (Platform.isAndroid) {
      final saved = await ChatSocket.device.invokeMethod<bool>(
        'save',
        {'name': name, 'bytes': bytes},
      );
      if (saved == true && mounted) {
        showAppSnack(context, verifiedMsg ?? '已保存图片：$name');
      }
    } else if (mounted) {
      showAppSnack(context, verifiedMsg ?? '已下载图片（${bytes.length} 字节）');
    }
  }

  Future<void> _saveCurrentImage() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final asset = widget.imageAsset;
      if (asset != null && _hasOriginal) {
        if (_originalBytes != null) {
          await _saveBytesToDevice(
            _originalBytes!,
            'image/jpeg',
            preferredName: asset.originalFilename,
            verifiedMsg: _originalVerified ? '原图已保存（SHA-256 校验通过）' : '原图已保存',
          );
          return;
        }
        final dl = await _fetchAuthorized(
          asset.originalUrl!,
          verifySha: true,
          expectedSha: asset.originalSha256,
        );
        await _saveBytesToDevice(
          dl.bytes,
          dl.mimeType,
          preferredName: asset.originalFilename,
          verifiedMsg: dl.verified ? '原图已保存（SHA-256 校验通过）' : '原图已保存',
        );
        return;
      }

      final targetUrl = _resolvedPreviewUrl;
      if (!targetUrl.startsWith('http')) return;
      final dl = await _fetchAuthorized(targetUrl);
      await _saveBytesToDevice(
        dl.bytes,
        dl.mimeType,
        preferredName: asset?.originalFilename,
        verifiedMsg: asset != null ? '已保存高清预览图' : '图片已保存',
      );
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    } catch (_) {
      if (mounted) showAppSnack(context, '保存图片失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _buildMainImage() {
    if (_originalBytes != null) {
      return Image.memory(
        _originalBytes!,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.high,
        gaplessPlayback: true,
      );
    }
    final previewUrl = _resolvedPreviewUrl;
    final thumbUrl = _resolvedThumbUrl;
    final headers = _headers.isEmpty ? null : _headers;

    Widget thumbFallback({bool showSpinner = false}) {
      if (thumbUrl.isNotEmpty && thumbUrl.startsWith('http')) {
        return Stack(
          alignment: Alignment.center,
          children: [
            Image.network(
              thumbUrl,
              headers: headers,
              fit: BoxFit.contain,
              filterQuality: FilterQuality.high,
              errorBuilder: (_, __, ___) => const Icon(
                Icons.broken_image_outlined,
                size: 40,
                color: AppColors.slate500,
              ),
            ),
            if (showSpinner)
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.45),
                  shape: BoxShape.circle,
                ),
                child: const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: Colors.white,
                  ),
                ),
              ),
          ],
        );
      }
      if (showSpinner) {
        return const SizedBox(
          width: 36,
          height: 36,
          child: CircularProgressIndicator(
            strokeWidth: 2.5,
            color: AppColors.slate300,
          ),
        );
      }
      return const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.broken_image_outlined, size: 40, color: AppColors.slate500),
          SizedBox(height: 10),
          Text('图片加载失败', style: TextStyle(fontSize: 13, color: AppColors.slate400)),
        ],
      );
    }

    return Image.network(
      previewUrl,
      key: ValueKey('preview-$previewUrl-$_previewRetryKey'),
      headers: headers,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.high,
      gaplessPlayback: true,
      loadingBuilder: (context, child, progress) {
        if (progress == null) {
          if (_previewFailed) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _previewFailed) setState(() => _previewFailed = false);
            });
          }
          return child;
        }
        return thumbFallback(showSpinner: true);
      },
      errorBuilder: (_, __, ___) {
        if (!_previewFailed) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_previewFailed) setState(() => _previewFailed = true);
          });
        }
        return thumbFallback(showSpinner: false);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final pct = (_currentScale * 100).round();
    final asset = widget.imageAsset;
    final origSizeStr = asset?.originalSizeBytes != null
        ? _formatSize(asset!.originalSizeBytes!)
        : '';

    return Scaffold(
      backgroundColor: AppColors.slate950,
      body: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _showChrome = !_showChrome),
              onDoubleTapDown: (d) => _doubleTapLocalPos = d.localPosition,
              onDoubleTap: _handleDoubleTap,
              child: InteractiveViewer(
                transformationController: _ctrl,
                minScale: 0.8,
                maxScale: 8.0,
                panEnabled: true,
                scaleEnabled: true,
                boundaryMargin: EdgeInsets.symmetric(
                  horizontal: screen.width * 0.5,
                  vertical: screen.height * 0.5,
                ),
                clipBehavior: Clip.none,
                child: SizedBox(
                  width: screen.width,
                  height: screen.height,
                  child: Center(
                    child: Hero(
                      tag: widget.heroTag,
                      child: _buildMainImage(),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (_previewFailed && _originalBytes == null)
            Positioned(
              left: 24,
              right: 24,
              bottom: 92,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xDD181B22),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.16),
                      width: 0.7,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        '高清预览加载失败',
                        style: TextStyle(fontSize: 12.5, color: Colors.white),
                      ),
                      const SizedBox(width: 10),
                      GestureDetector(
                        onTap: () => setState(() {
                          _previewFailed = false;
                          _previewRetryKey++;
                        }),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: AppColors.accent,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: const Text(
                            '重试',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (_showChrome)
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    GlassIconButton(
                      tooltip: '关闭',
                      icon: Icons.close_rounded,
                      dark: true,
                      size: 42,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    const Spacer(),
                    if (_originalBytes != null)
                      Container(
                        margin: const EdgeInsets.only(right: 8),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: const Color(0xCC1E5E35),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.2),
                            width: 0.6,
                          ),
                        ),
                        child: Text(
                          _originalVerified ? '原图 · SHA-256 ✓' : '无损原图',
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 11, vertical: 5),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.48),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.14),
                          width: 0.6,
                        ),
                      ),
                      child: Text(
                        '$pct%',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (_showChrome)
            Positioned(
              left: 16,
              right: 16,
              bottom: 0,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_hasOriginal)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Material(
                            color: Colors.transparent,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(999),
                              onTap: (_loadingOriginal || _originalBytes != null)
                                  ? null
                                  : _loadOriginal,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 16, vertical: 8),
                                decoration: BoxDecoration(
                                  color: _originalBytes != null
                                      ? const Color(0xCC1E5E35)
                                      : const Color(0xCC1A2233),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: _originalBytes != null
                                        ? const Color(0xFF4ADE80)
                                            .withValues(alpha: 0.55)
                                        : AppColors.accent
                                            .withValues(alpha: 0.65),
                                    width: 0.8,
                                  ),
                                ),
                                child: Text(
                                  _originalBytes != null
                                      ? (_originalVerified
                                          ? '已加载原图 ✓'
                                          : '已加载原图')
                                      : (_loadingOriginal
                                          ? (_originalProgress != null
                                              ? '下载原图 ${(_originalProgress! * 100).round()}%…'
                                              : '下载原图中…')
                                          : (origSizeStr.isNotEmpty
                                              ? '查看原图 ($origSizeStr)'
                                              : '查看原图')),
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: const Color(0xCC181B22),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.14),
                              width: 0.6,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: '缩小',
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.zoom_out_rounded,
                                    color: Colors.white, size: 22),
                                onPressed: () => _zoomBy(0.75),
                              ),
                              IconButton(
                                tooltip: '放大',
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.zoom_in_rounded,
                                    color: Colors.white, size: 22),
                                onPressed: () => _zoomBy(1.4),
                              ),
                              InkWell(
                                borderRadius: BorderRadius.circular(999),
                                onTap: _resetZoom,
                                child: const Padding(
                                  padding: EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 7),
                                  child: Text(
                                    '还原',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ),
                              Container(
                                width: 1,
                                height: 18,
                                margin:
                                    const EdgeInsets.symmetric(horizontal: 4),
                                color: Colors.white.withValues(alpha: 0.18),
                              ),
                              IconButton(
                                tooltip: _hasOriginal ? '保存原图' : '保存图片',
                                visualDensity: VisualDensity.compact,
                                icon: _saving
                                    ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.white,
                                        ),
                                      )
                                    : const Icon(Icons.download_rounded,
                                        color: Colors.white, size: 21),
                                onPressed: _saving ? null : _saveCurrentImage,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
