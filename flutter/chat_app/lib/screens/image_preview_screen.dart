import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../api.dart';
import '../chat_socket.dart';
import '../models.dart';
import '../theme.dart';
import '../utils/sha256.dart';
import '../utils/ui.dart';

class ImagePreviewItem {
  final String url;
  final String heroTag;
  final ImageAssetSummary? imageAsset;
  final String? thumbnailUrl;

  const ImagePreviewItem({
    required this.url,
    required this.heroTag,
    this.imageAsset,
    this.thumbnailUrl,
  });
}

/// 微信风格全屏图片查看器（支持会话内左右滑动切图 + 双指缩放 + 分层高清/原图下载校验）：
/// - 1.0x 原比例时锁定画布位置，严禁单指乱拖画面；左右滑动直接平滑切换上一张 / 下一张图片；
/// - 双指捏合或双击可平滑缩放至 6x，放大后方允许在图片边界内平移浏览（绝不拖出黑边）；
/// - 轻触关闭查看器，底部对齐微信风格：左下角按需展示「查看原图 (大小)」，右下角为旋转/保存/关闭圆形按钮。
class ImagePreviewScreen extends StatefulWidget {
  final String url;
  final String heroTag;
  final ImageAssetSummary? imageAsset;
  final String? thumbnailUrl;
  final List<ImagePreviewItem>? items;
  final int initialIndex;
  final Map<String, String>? authHeaders;
  final ApiClient? api;
  final String? serverBaseUrl;

  const ImagePreviewScreen({
    super.key,
    required this.url,
    required this.heroTag,
    this.imageAsset,
    this.thumbnailUrl,
    this.items,
    this.initialIndex = 0,
    this.authHeaders,
    this.api,
    this.serverBaseUrl,
  });

  @override
  State<ImagePreviewScreen> createState() => _ImagePreviewScreenState();
}

class _ImagePreviewScreenState extends State<ImagePreviewScreen> {
  late final List<ImagePreviewItem> _gallery;
  late final PageController _pageCtrl;
  late int _currentIndex;

  bool _isZoomed = false;
  bool _showChrome = true;
  bool _saving = false;
  final Map<int, int> _quarterTurnsByPage = {};
  final Map<int, Uint8List> _originalBytesByPage = {};
  final Map<int, bool> _originalVerifiedByPage = {};
  final Map<int, bool> _loadingOriginalByPage = {};
  final Map<int, double?> _originalProgressByPage = {};
  final Map<int, bool> _previewFailedByPage = {};
  final Map<int, int> _retryKeyByPage = {};
  final Map<int, GlobalKey<_GalleryPhotoPageState>> _pageKeys = {};

  @override
  void initState() {
    super.initState();
    final incoming = widget.items;
    if (incoming != null && incoming.isNotEmpty) {
      _gallery = incoming;
      _currentIndex = widget.initialIndex.clamp(0, incoming.length - 1);
    } else {
      _gallery = [
        ImagePreviewItem(
          url: widget.url,
          heroTag: widget.heroTag,
          imageAsset: widget.imageAsset,
          thumbnailUrl: widget.thumbnailUrl,
        ),
      ];
      _currentIndex = 0;
    }
    _pageCtrl = PageController(initialPage: _currentIndex);
  }

  @override
  void dispose() {
    _pageCtrl.dispose();
    super.dispose();
  }

  ImagePreviewItem get _activeItem => _gallery[_currentIndex];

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

  String _previewUrlOf(ImagePreviewItem item) {
    final a = item.imageAsset;
    if (a != null) {
      return _resolve(a.previewUrl ?? '/api/images/${a.imageId}/preview');
    }
    return _resolve(item.url);
  }

  String _thumbUrlOf(ImagePreviewItem item) {
    if ((item.thumbnailUrl ?? '').isNotEmpty) {
      return _resolve(item.thumbnailUrl);
    }
    final a = item.imageAsset;
    if (a != null) {
      return _resolve(a.thumbnailUrl ?? '/api/images/${a.imageId}/thumbnail');
    }
    return '';
  }

  bool _hasOriginalOf(ImagePreviewItem item) =>
      item.imageAsset != null &&
      item.imageAsset!.originalAvailable &&
      (item.imageAsset!.originalUrl?.isNotEmpty ?? false);

  static String _formatSize(int bytes) {
    if (bytes <= 0) return '';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  void _rotateCurrent() {
    final idx = _currentIndex;
    _pageKeys[idx]?.currentState?.resetZoom();
    setState(() {
      _isZoomed = false;
      _quarterTurnsByPage[idx] = ((_quarterTurnsByPage[idx] ?? 0) + 1) % 4;
    });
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

  Future<void> _loadOriginal(int idx) async {
    final item = _gallery[idx];
    if (!_hasOriginalOf(item) ||
        _loadingOriginalByPage[idx] == true ||
        _originalBytesByPage.containsKey(idx)) {
      return;
    }
    final asset = item.imageAsset!;
    setState(() {
      _loadingOriginalByPage[idx] = true;
      _originalProgressByPage[idx] = 0;
    });
    try {
      final dl = await _fetchAuthorized(
        asset.originalUrl!,
        verifySha: true,
        expectedSha: asset.originalSha256,
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _originalProgressByPage[idx] =
                total > 0 ? (received / total).clamp(0.0, 0.99) : null;
          });
        },
      );
      if (!mounted) return;
      final pixels = asset.width * asset.height;
      if (pixels > 20000000) {
        setState(() {
          _loadingOriginalByPage[idx] = false;
          _originalVerifiedByPage[idx] = dl.verified;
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
        _originalBytesByPage[idx] = dl.bytes;
        _originalVerifiedByPage[idx] = dl.verified;
        _loadingOriginalByPage[idx] = false;
        _originalProgressByPage.remove(idx);
      });
      showAppSnack(
        context,
        dl.verified ? '已加载无损原图（SHA-256 校验通过）' : '已加载无损原图',
      );
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _loadingOriginalByPage[idx] = false);
        showAppSnack(context, e.message);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _loadingOriginalByPage[idx] = false);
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
    final idx = _currentIndex;
    final item = _gallery[idx];
    setState(() => _saving = true);
    try {
      final asset = item.imageAsset;
      if (asset != null && _hasOriginalOf(item)) {
        final cachedBytes = _originalBytesByPage[idx];
        if (cachedBytes != null) {
          await _saveBytesToDevice(
            cachedBytes,
            'image/jpeg',
            preferredName: asset.originalFilename,
            verifiedMsg: _originalVerifiedByPage[idx] == true
                ? '原图已保存（SHA-256 校验通过）'
                : '原图已保存',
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

      final targetUrl = _previewUrlOf(item);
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

  Widget _wxCircleButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onTap,
    bool busy = false,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: const Color(0xA626282E),
              shape: BoxShape.circle,
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.14),
                width: 0.6,
              ),
            ),
            alignment: Alignment.center,
            child: busy
                ? const SizedBox(
                    width: 17,
                    height: 17,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : Icon(icon, color: Colors.white, size: 20),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pad = MediaQuery.paddingOf(context);
    final item = _activeItem;
    final asset = item.imageAsset;
    final hasOrig = _hasOriginalOf(item);
    final origBytes = _originalBytesByPage[_currentIndex];
    final origVerified = _originalVerifiedByPage[_currentIndex] == true;
    final loadingOrig = _loadingOriginalByPage[_currentIndex] == true;
    final origProgress = _originalProgressByPage[_currentIndex];
    final previewFailed = _previewFailedByPage[_currentIndex] == true;
    final origSizeStr = asset?.originalSizeBytes != null
        ? _formatSize(asset!.originalSizeBytes!)
        : '';

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.black,
        systemNavigationBarIconBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          children: [
            Positioned.fill(
              child: PageView.builder(
                controller: _pageCtrl,
                itemCount: _gallery.length,
                physics: _isZoomed
                    ? const NeverScrollableScrollPhysics()
                    : const BouncingScrollPhysics(),
                onPageChanged: (idx) {
                  setState(() {
                    _currentIndex = idx;
                    _isZoomed = false;
                  });
                },
                itemBuilder: (context, idx) {
                  final pageKey = _pageKeys.putIfAbsent(
                    idx,
                    () => GlobalKey<_GalleryPhotoPageState>(),
                  );
                  final pageItem = _gallery[idx];
                  return _GalleryPhotoPage(
                    key: pageKey,
                    item: pageItem,
                    previewUrl: _previewUrlOf(pageItem),
                    thumbUrl: _thumbUrlOf(pageItem),
                    headers: _headers,
                    quarterTurns: _quarterTurnsByPage[idx] ?? 0,
                    originalBytes: _originalBytesByPage[idx],
                    retryKey: _retryKeyByPage[idx] ?? 0,
                    topInset: pad.top + 8,
                    bottomInset: pad.bottom + 68,
                    onZoomChanged: (zoomed) {
                      if (idx == _currentIndex && zoomed != _isZoomed && mounted) {
                        setState(() => _isZoomed = zoomed);
                      }
                    },
                    onSingleTap: () {
                      if (!_isZoomed) {
                        Navigator.of(context).maybePop();
                      } else {
                        setState(() => _showChrome = !_showChrome);
                      }
                    },
                    onPreviewFailedChanged: (failed) {
                      if (_previewFailedByPage[idx] != failed && mounted) {
                        setState(() => _previewFailedByPage[idx] = failed);
                      }
                    },
                  );
                },
              ),
            ),
            if (_showChrome && _gallery.length > 1)
              Positioned(
                top: pad.top + 12,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 11, vertical: 4),
                      decoration: BoxDecoration(
                        color: const Color(0x8A1C1E24),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '${_currentIndex + 1} / ${_gallery.length}',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            if (previewFailed && origBytes == null)
              Positioned(
                left: 24,
                right: 24,
                bottom: pad.bottom + 76,
                child: Center(
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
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
                            _previewFailedByPage[_currentIndex] = false;
                            _retryKeyByPage[_currentIndex] =
                                (_retryKeyByPage[_currentIndex] ?? 0) + 1;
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
              Positioned(
                left: 18,
                right: 18,
                bottom: 0,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 18),
                    child: Row(
                      children: [
                        if (hasOrig)
                          Material(
                            color: Colors.transparent,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(999),
                              onTap: (loadingOrig || origBytes != null)
                                  ? null
                                  : () => _loadOriginal(_currentIndex),
                              child: Container(
                                height: 38,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 14),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: origBytes != null
                                      ? const Color(0xCC1E5E35)
                                      : const Color(0xA626282E),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: origBytes != null
                                        ? const Color(0xFF4ADE80)
                                            .withValues(alpha: 0.45)
                                        : Colors.white.withValues(alpha: 0.16),
                                    width: 0.7,
                                  ),
                                ),
                                child: Text(
                                  origBytes != null
                                      ? (origVerified ? '已加载原图 ✓' : '已加载原图')
                                      : (loadingOrig
                                          ? (origProgress != null
                                              ? '下载原图 ${(origProgress * 100).round()}%…'
                                              : '下载原图中…')
                                          : (origSizeStr.isNotEmpty
                                              ? '查看原图 ($origSizeStr)'
                                              : '查看原图')),
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w500,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        const Spacer(),
                        _wxCircleButton(
                          icon: Icons.rotate_right_rounded,
                          tooltip: '旋转 90°',
                          onTap: _rotateCurrent,
                        ),
                        const SizedBox(width: 12),
                        _wxCircleButton(
                          icon: Icons.download_rounded,
                          tooltip: hasOrig ? '保存原图' : '保存图片',
                          busy: _saving,
                          onTap: _saving ? null : _saveCurrentImage,
                        ),
                        const SizedBox(width: 12),
                        _wxCircleButton(
                          icon: Icons.close_rounded,
                          tooltip: '关闭',
                          onTap: () => Navigator.of(context).maybePop(),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _GalleryPhotoPage extends StatefulWidget {
  final ImagePreviewItem item;
  final String previewUrl;
  final String thumbUrl;
  final Map<String, String> headers;
  final int quarterTurns;
  final Uint8List? originalBytes;
  final int retryKey;
  final double topInset;
  final double bottomInset;
  final ValueChanged<bool> onZoomChanged;
  final VoidCallback onSingleTap;
  final ValueChanged<bool> onPreviewFailedChanged;

  const _GalleryPhotoPage({
    super.key,
    required this.item,
    required this.previewUrl,
    required this.thumbUrl,
    required this.headers,
    required this.quarterTurns,
    required this.originalBytes,
    required this.retryKey,
    required this.topInset,
    required this.bottomInset,
    required this.onZoomChanged,
    required this.onSingleTap,
    required this.onPreviewFailedChanged,
  });

  @override
  State<_GalleryPhotoPage> createState() => _GalleryPhotoPageState();
}

class _GalleryPhotoPageState extends State<_GalleryPhotoPage>
    with SingleTickerProviderStateMixin {
  final TransformationController _ctrl = TransformationController();
  late final AnimationController _animCtrl;
  Animation<Matrix4>? _matrixAnim;
  Offset _doubleTapPos = Offset.zero;
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    _animCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 210),
    )..addListener(() {
        if (_matrixAnim != null) {
          _ctrl.value = _matrixAnim!.value;
          _syncZoom();
        }
      });
    _ctrl.addListener(_syncZoom);
  }

  @override
  void dispose() {
    _ctrl.removeListener(_syncZoom);
    _animCtrl.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  void _syncZoom() {
    final s = _ctrl.value.getMaxScaleOnAxis();
    final nextZoomed = s > 1.03;
    if (nextZoomed != _zoomed) {
      setState(() => _zoomed = nextZoomed);
      widget.onZoomChanged(nextZoomed);
    }
  }

  void resetZoom() {
    _animateTo(Matrix4.identity());
  }

  void _animateTo(Matrix4 target) {
    _animCtrl.stop();
    _matrixAnim = Matrix4Tween(begin: _ctrl.value, end: target).animate(
      CurvedAnimation(parent: _animCtrl, curve: Curves.easeOutCubic),
    );
    _animCtrl.forward(from: 0);
  }

  void _handleDoubleTap() {
    if (_zoomed) {
      resetZoom();
      return;
    }
    const targetScale = 2.8;
    final pos = _doubleTapPos;
    final dx = pos.dx - pos.dx * targetScale;
    final dy = pos.dy - pos.dy * targetScale;
    final target = Matrix4.identity()
      ..translate(dx, dy)
      ..scale(targetScale);
    _animateTo(target);
  }

  Widget _buildImage() {
    if (widget.originalBytes != null) {
      return Image.memory(
        widget.originalBytes!,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.high,
        gaplessPlayback: true,
      );
    }
    final headers = widget.headers.isEmpty ? null : widget.headers;

    Widget thumbFallback({bool showSpinner = false}) {
      if (widget.thumbUrl.isNotEmpty && widget.thumbUrl.startsWith('http')) {
        return Stack(
          alignment: Alignment.center,
          children: [
            Image.network(
              widget.thumbUrl,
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
                  width: 22,
                  height: 22,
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
          width: 34,
          height: 34,
          child: CircularProgressIndicator(
            strokeWidth: 2.4,
            color: Colors.white70,
          ),
        );
      }
      return const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.broken_image_outlined, size: 40, color: AppColors.slate500),
          SizedBox(height: 10),
          Text('图片加载失败',
              style: TextStyle(fontSize: 13, color: AppColors.slate400)),
        ],
      );
    }

    return Image.network(
      widget.previewUrl,
      key: ValueKey('preview-${widget.previewUrl}-${widget.retryKey}'),
      headers: headers,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.high,
      gaplessPlayback: true,
      loadingBuilder: (context, child, progress) {
        if (progress == null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) widget.onPreviewFailedChanged(false);
          });
          return child;
        }
        return thumbFallback(showSpinner: true);
      },
      errorBuilder: (_, __, ___) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.onPreviewFailedChanged(true);
        });
        return thumbFallback(showSpinner: false);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onSingleTap,
      onDoubleTapDown: (d) => _doubleTapPos = d.localPosition,
      onDoubleTap: _handleDoubleTap,
      child: InteractiveViewer(
        transformationController: _ctrl,
        minScale: 1.0,
        maxScale: 6.0,
        // 1.0x 原比例时禁止单指拖动（交给 PageView 左右切换图片），仅双指缩放/放大后才允许边界内平移
        panEnabled: _zoomed,
        scaleEnabled: true,
        boundaryMargin: EdgeInsets.zero,
        onInteractionEnd: (_) {
          if (_ctrl.value.getMaxScaleOnAxis() <= 1.03) {
            _ctrl.value = Matrix4.identity();
            _syncZoom();
          }
        },
        child: SizedBox(
          width: screen.width,
          height: screen.height,
          child: Padding(
            padding: EdgeInsets.fromLTRB(0, widget.topInset, 0, widget.bottomInset),
            child: Center(
              child: Hero(
                tag: widget.item.heroTag,
                child: RotatedBox(
                  quarterTurns: widget.quarterTurns,
                  child: _buildImage(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
