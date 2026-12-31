import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 图片发送前预览与编辑返回结果。
class ImageSendResult {
  /// 最终待上传的本地文件路径（若用户进行了编辑则为新生成的高清图片路径；未编辑则为原图路径）。
  final String filePath;

  /// 是否勾选了「原图」模式。
  final bool sendOriginal;

  /// 用户是否对原图执行了编辑（涂鸦/马赛克/文字/旋转/裁剪）。
  final bool edited;

  const ImageSendResult({
    required this.filePath,
    required this.sendOriginal,
    required this.edited,
  });
}

enum _EditTool { none, brush, mosaic, text, crop }

class _Stroke {
  final List<Offset> points; // 归一化坐标 (0..1) 相对于当前画布尺寸
  final Color color;
  final double widthRatio;
  final bool mosaic;

  _Stroke({
    required this.points,
    required this.color,
    required this.widthRatio,
    this.mosaic = false,
  });
}

class _TextOverlay {
  String text;
  Offset pos; // 归一化坐标 (0..1)
  Color color;

  _TextOverlay({
    required this.text,
    required this.pos,
    required this.color,
  });
}

/// 微信风格「发送图片」预览与内置编辑页：
/// 底部严格对齐微信布局：左侧「编辑」、中间「○ 原图 (大小)」、右侧绿色「发送」。
/// 支持画笔涂鸦、马赛克打码、文字标注、90° 旋转、裁剪与撤销。
class ImageSendEditorScreen extends StatefulWidget {
  final String filePath;
  final int initialFileSize;
  final bool allowOriginal;

  const ImageSendEditorScreen({
    super.key,
    required this.filePath,
    required this.initialFileSize,
    this.allowOriginal = true,
  });

  @override
  State<ImageSendEditorScreen> createState() => _ImageSendEditorScreenState();
}

class _ImageSendEditorScreenState extends State<ImageSendEditorScreen> {
  static const List<Color> _palette = [
    Color(0xFFFA5151), // 微信红
    Color(0xFFFFC300), // 明黄
    Color(0xFF07C160), // 微信绿
    Color(0xFF10AEFF), // 亮蓝
    Color(0xFFFFFFFF), // 纯白
    Color(0xFF191919), // 深黑
  ];

  late String _currentPath;
  late int _currentSize;
  bool _sendOriginal = false;
  bool _edited = false;
  bool _editing = false;
  bool _saving = false;

  ui.Image? _decoded;
  _EditTool _tool = _EditTool.brush;
  Color _brushColor = _palette.first;
  int _quarterTurns = 0; // 0,1,2,3
  Rect _cropRect = const Rect.fromLTWH(0, 0, 1, 1); // 归一化裁剪框
  int? _activeCropCorner; // 0:TL 1:TR 2:BL 3:BR 4:MOVE
  Offset? _lastCropDrag;

  final List<_Stroke> _strokes = [];
  final List<_TextOverlay> _texts = [];
  final List<String> _undoStack = []; // 'stroke' | 'text' | 'rotate'
  int? _draggingTextIdx;

  @override
  void initState() {
    super.initState();
    _currentPath = widget.filePath;
    _currentSize = widget.initialFileSize;
    _loadDecoded(_currentPath);
  }

  @override
  void dispose() {
    _decoded?.dispose();
    super.dispose();
  }

  Future<void> _loadDecoded(String path) async {
    try {
      final bytes = await File(path).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      final old = _decoded;
      setState(() => _decoded = frame.image);
      old?.dispose();
    } catch (_) {}
  }

  static String _fmtBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  void _enterEditMode() {
    setState(() {
      _editing = true;
      _tool = _EditTool.brush;
      _quarterTurns = 0;
      _cropRect = const Rect.fromLTWH(0, 0, 1, 1);
      _strokes.clear();
      _texts.clear();
      _undoStack.clear();
    });
  }

  void _cancelEditMode() {
    setState(() {
      _editing = false;
      _strokes.clear();
      _texts.clear();
      _undoStack.clear();
      _quarterTurns = 0;
      _cropRect = const Rect.fromLTWH(0, 0, 1, 1);
    });
  }

  void _undo() {
    if (_undoStack.isEmpty) return;
    final last = _undoStack.removeLast();
    setState(() {
      if (last == 'stroke' && _strokes.isNotEmpty) {
        _strokes.removeLast();
      } else if (last == 'text' && _texts.isNotEmpty) {
        _texts.removeLast();
      } else if (last == 'rotate') {
        _quarterTurns = (_quarterTurns + 3) % 4;
      }
    });
  }

  bool get _hasPendingEdits =>
      _strokes.isNotEmpty ||
      _texts.isNotEmpty ||
      _quarterTurns != 0 ||
      _cropRect != const Rect.fromLTWH(0, 0, 1, 1);

  Future<void> _promptAddText() async {
    final ctrl = TextEditingController();
    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF262626),
        title: const Text('添加文字标注', style: TextStyle(color: Colors.white)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 60,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(
            hintText: '输入要叠加在图片上的文字',
            hintStyle: TextStyle(color: Colors.white54),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消', style: TextStyle(color: Colors.white70)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF07C160),
              minimumSize: const Size(76, 40),
            ),
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('添加'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (!mounted || chosen == null || chosen.isEmpty) return;
    setState(() {
      _texts.add(_TextOverlay(
        text: chosen,
        pos: const Offset(0.5, 0.5),
        color: _brushColor,
      ));
      _undoStack.add('text');
      _tool = _EditTool.text;
    });
  }

  void _setCropAspect(double? aspect, Size canvasSize) {
    if (aspect == null) {
      setState(() => _cropRect = const Rect.fromLTWH(0.05, 0.05, 0.9, 0.9));
      return;
    }
    final canvasAspect = canvasSize.width / math.max(1.0, canvasSize.height);
    double w = 0.88;
    double h = w * canvasAspect / aspect;
    if (h > 0.88) {
      h = 0.88;
      w = h * aspect / canvasAspect;
    }
    setState(() {
      _cropRect = Rect.fromCenter(
        center: const Offset(0.5, 0.5),
        width: w.clamp(0.15, 1.0),
        height: h.clamp(0.15, 1.0),
      );
    });
  }

  Future<void> _commitEdits() async {
    if (!_hasPendingEdits) {
      setState(() => _editing = false);
      return;
    }
    final img = _decoded;
    if (img == null) {
      setState(() => _editing = false);
      return;
    }
    setState(() => _saving = true);
    try {
      final rotated = _quarterTurns % 2 == 1;
      final fullW = (rotated ? img.height : img.width).toDouble();
      final fullH = (rotated ? img.width : img.height).toDouble();
      // 限制最大边 2560px，保证清晰度且避免 OOM
      final downScale = math.min(1.0, 2560.0 / math.max(fullW, fullH));
      final stageW = math.max(1, (fullW * downScale).round());
      final stageH = math.max(1, (fullH * downScale).round());

      final rec1 = ui.PictureRecorder();
      final c1 = Canvas(rec1, Rect.fromLTWH(0, 0, stageW.toDouble(), stageH.toDouble()));
      c1.save();
      c1.translate(stageW / 2, stageH / 2);
      c1.rotate(_quarterTurns * math.pi / 2);
      final drawW = (rotated ? stageH : stageW).toDouble();
      final drawH = (rotated ? stageW : stageH).toDouble();
      c1.drawImageRect(
        img,
        Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        Rect.fromCenter(center: Offset.zero, width: drawW, height: drawH),
        Paint()..filterQuality = FilterQuality.high,
      );
      c1.restore();

      _paintAnnotations(c1, Size(stageW.toDouble(), stageH.toDouble()));
      final pic1 = rec1.endRecording();
      final annotated = await pic1.toImage(stageW, stageH);
      pic1.dispose();

      ui.Image finalImg = annotated;
      if (_cropRect != const Rect.fromLTWH(0, 0, 1, 1)) {
        final sx = (_cropRect.left * stageW).clamp(0.0, stageW - 1.0);
        final sy = (_cropRect.top * stageH).clamp(0.0, stageH - 1.0);
        final sw = (_cropRect.width * stageW).clamp(16.0, stageW - sx);
        final sh = (_cropRect.height * stageH).clamp(16.0, stageH - sy);
        final outW = math.max(1, sw.round());
        final outH = math.max(1, sh.round());
        final rec2 = ui.PictureRecorder();
        final c2 = Canvas(rec2, Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()));
        c2.drawImageRect(
          annotated,
          Rect.fromLTWH(sx, sy, sw, sh),
          Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
          Paint()..filterQuality = FilterQuality.high,
        );
        final pic2 = rec2.endRecording();
        finalImg = await pic2.toImage(outW, outH);
        pic2.dispose();
        annotated.dispose();
      }

      final byteData = await finalImg.toByteData(format: ui.ImageByteFormat.png);
      finalImg.dispose();
      if (byteData == null) throw StateError('导出编辑图片失败');
      final bytes = byteData.buffer.asUint8List();
      final outFile = File(
        '${Directory.systemTemp.path}${Platform.pathSeparator}wenhe_edit_${DateTime.now().millisecondsSinceEpoch}.png',
      );
      await outFile.writeAsBytes(bytes, flush: true);
      await _loadDecoded(outFile.path);
      if (!mounted) return;
      setState(() {
        _currentPath = outFile.path;
        _currentSize = bytes.length;
        _edited = true;
        _editing = false;
        _strokes.clear();
        _texts.clear();
        _undoStack.clear();
        _quarterTurns = 0;
        _cropRect = const Rect.fromLTWH(0, 0, 1, 1);
      });
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('保存编辑图片失败，请重试')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _paintAnnotations(Canvas canvas, Size size) {
    final minEdge = math.min(size.width, size.height);
    for (final s in _strokes) {
      if (s.points.isEmpty) continue;
      if (s.mosaic) {
        final cell = math.max(8.0, minEdge * 0.022);
        final drawn = <String>{};
        for (final pt in s.points) {
          final cx = pt.dx * size.width;
          final cy = pt.dy * size.height;
          for (var dx = -1; dx <= 1; dx++) {
            for (var dy = -1; dy <= 1; dy++) {
              final gx = ((cx / cell).floor() + dx);
              final gy = ((cy / cell).floor() + dy);
              final key = '$gx,$gy';
              if (!drawn.add(key)) continue;
              final shade = ((gx * 37 + gy * 17) & 3);
              final c = switch (shade) {
                0 => const Color(0xFFD2D5DB),
                1 => const Color(0xFF8E95A0),
                2 => const Color(0xFFB3B9C4),
                _ => const Color(0xFF6B7280),
              };
              canvas.drawRect(
                Rect.fromLTWH(gx * cell, gy * cell, cell, cell),
                Paint()..color = c,
              );
            }
          }
        }
      } else {
        final paint = Paint()
          ..color = s.color
          ..strokeWidth = math.max(3.0, minEdge * s.widthRatio)
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke;
        if (s.points.length == 1) {
          final p = Offset(s.points.first.dx * size.width, s.points.first.dy * size.height);
          canvas.drawCircle(p, paint.strokeWidth / 2, Paint()..color = s.color);
        } else {
          final path = Path()
            ..moveTo(s.points.first.dx * size.width, s.points.first.dy * size.height);
          for (var i = 1; i < s.points.length; i++) {
            path.lineTo(s.points[i].dx * size.width, s.points[i].dy * size.height);
          }
          canvas.drawPath(path, paint);
        }
      }
    }

    for (final t in _texts) {
      final fontSize = math.max(18.0, minEdge * 0.055);
      final tp = TextPainter(
        text: TextSpan(
          text: t.text,
          style: TextStyle(
            color: t.color,
            fontSize: fontSize,
            fontWeight: FontWeight.w700,
            shadows: [
              Shadow(
                color: t.color.computeLuminance() > 0.5
                    ? Colors.black87
                    : Colors.white70,
                blurRadius: 4,
              ),
            ],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: size.width * 0.88);
      final origin = Offset(
        (t.pos.dx * size.width - tp.width / 2).clamp(6.0, math.max(6.0, size.width - tp.width - 6)),
        (t.pos.dy * size.height - tp.height / 2).clamp(6.0, math.max(6.0, size.height - tp.height - 6)),
      );
      tp.paint(canvas, origin);
    }
  }

  void _sendNow() {
    if (_saving) return;
    Navigator.of(context).pop(ImageSendResult(
      filePath: _currentPath,
      sendOriginal: _sendOriginal,
      edited: _edited,
    ));
  }

  Size _displayCanvasSize(BoxConstraints constraints) {
    final img = _decoded;
    if (img == null) {
      return Size(constraints.maxWidth, constraints.maxHeight);
    }
    final rotated = _quarterTurns % 2 == 1;
    final iw = (rotated ? img.height : img.width).toDouble();
    final ih = (rotated ? img.width : img.height).toDouble();
    final scale = math.min(
      constraints.maxWidth / math.max(1.0, iw),
      constraints.maxHeight / math.max(1.0, ih),
    );
    return Size(iw * scale, ih * scale);
  }

  void _onCanvasPanStart(DragStartDetails d, Size canvasSize) {
    if (!_editing) return;
    final p = Offset(
      (d.localPosition.dx / canvasSize.width).clamp(0.0, 1.0),
      (d.localPosition.dy / canvasSize.height).clamp(0.0, 1.0),
    );
    if (_tool == _EditTool.brush || _tool == _EditTool.mosaic) {
      setState(() {
        _strokes.add(_Stroke(
          points: [p],
          color: _brushColor,
          widthRatio: 0.014,
          mosaic: _tool == _EditTool.mosaic,
        ));
        _undoStack.add('stroke');
      });
    } else if (_tool == _EditTool.text && _texts.isNotEmpty) {
      var bestIdx = -1;
      var bestDist = 0.18;
      for (var i = 0; i < _texts.length; i++) {
        final dist = (_texts[i].pos - p).distance;
        if (dist < bestDist) {
          bestDist = dist;
          bestIdx = i;
        }
      }
      _draggingTextIdx = bestIdx >= 0 ? bestIdx : _texts.length - 1;
    } else if (_tool == _EditTool.crop) {
      const hit = 0.12;
      if ((p - _cropRect.topLeft).distance < hit) {
        _activeCropCorner = 0;
      } else if ((p - _cropRect.topRight).distance < hit) {
        _activeCropCorner = 1;
      } else if ((p - _cropRect.bottomLeft).distance < hit) {
        _activeCropCorner = 2;
      } else if ((p - _cropRect.bottomRight).distance < hit) {
        _activeCropCorner = 3;
      } else if (_cropRect.contains(p)) {
        _activeCropCorner = 4;
      } else {
        _activeCropCorner = null;
      }
      _lastCropDrag = p;
    }
  }

  void _onCanvasPanUpdate(DragUpdateDetails d, Size canvasSize) {
    if (!_editing) return;
    final p = Offset(
      (d.localPosition.dx / canvasSize.width).clamp(0.0, 1.0),
      (d.localPosition.dy / canvasSize.height).clamp(0.0, 1.0),
    );
    if ((_tool == _EditTool.brush || _tool == _EditTool.mosaic) && _strokes.isNotEmpty) {
      setState(() => _strokes.last.points.add(p));
    } else if (_tool == _EditTool.text && _draggingTextIdx != null) {
      setState(() => _texts[_draggingTextIdx!].pos = p);
    } else if (_tool == _EditTool.crop && _activeCropCorner != null && _lastCropDrag != null) {
      const minSpan = 0.15;
      var l = _cropRect.left;
      var t = _cropRect.top;
      var r = _cropRect.right;
      var b = _cropRect.bottom;
      switch (_activeCropCorner) {
        case 0:
          l = p.dx.clamp(0.0, r - minSpan);
          t = p.dy.clamp(0.0, b - minSpan);
          break;
        case 1:
          r = p.dx.clamp(l + minSpan, 1.0);
          t = p.dy.clamp(0.0, b - minSpan);
          break;
        case 2:
          l = p.dx.clamp(0.0, r - minSpan);
          b = p.dy.clamp(t + minSpan, 1.0);
          break;
        case 3:
          r = p.dx.clamp(l + minSpan, 1.0);
          b = p.dy.clamp(t + minSpan, 1.0);
          break;
        case 4:
          final delta = p - _lastCropDrag!;
          final w = r - l;
          final h = b - t;
          l = (l + delta.dx).clamp(0.0, 1.0 - w);
          t = (t + delta.dy).clamp(0.0, 1.0 - h);
          r = l + w;
          b = t + h;
          break;
      }
      _lastCropDrag = p;
      setState(() => _cropRect = Rect.fromLTRB(l, t, r, b));
    }
  }

  void _onCanvasPanEnd(DragEndDetails _) {
    _draggingTextIdx = null;
    _activeCropCorner = null;
    _lastCropDrag = null;
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Column(
            children: [
              // 顶部栏
              SizedBox(
                height: 52,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    children: [
                      if (_editing) ...[
                        TextButton(
                          onPressed: _saving ? null : _cancelEditMode,
                          child: const Text(
                            '取消',
                            style: TextStyle(color: Colors.white, fontSize: 15.5),
                          ),
                        ),
                        const Spacer(),
                        if (_undoStack.isNotEmpty)
                          IconButton(
                            tooltip: '撤销',
                            onPressed: _saving ? null : _undo,
                            icon: const Icon(Icons.undo_rounded, color: Colors.white),
                          ),
                        const SizedBox(width: 4),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF07C160),
                            minimumSize: const Size(68, 34),
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          onPressed: _saving ? null : _commitEdits,
                          child: _saving
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2, color: Colors.white),
                                )
                              : const Text(
                                  '完成',
                                  style: TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w600),
                                ),
                        ),
                      ] else ...[
                        IconButton(
                          tooltip: '返回',
                          onPressed: () => Navigator.of(context).pop(null),
                          icon: const Icon(
                            Icons.arrow_back_ios_new_rounded,
                            color: Colors.white,
                            size: 21,
                          ),
                        ),
                        const Spacer(),
                        if (_decoded != null)
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '${_decoded!.width}×${_decoded!.height} · ${_fmtBytes(_currentSize)}',
                              style: const TextStyle(
                                  color: Colors.white70, fontSize: 11.5),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),

              // 中央高清画布舞台
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final canvasSize = _displayCanvasSize(constraints);
                      return Center(
                        child: GestureDetector(
                          onPanStart: _editing
                              ? (d) => _onCanvasPanStart(d, canvasSize)
                              : null,
                          onPanUpdate: _editing
                              ? (d) => _onCanvasPanUpdate(d, canvasSize)
                              : null,
                          onPanEnd: _editing ? _onCanvasPanEnd : null,
                          child: SizedBox(
                            width: canvasSize.width,
                            height: canvasSize.height,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                RotatedBox(
                                  quarterTurns: _quarterTurns,
                                  child: Image.file(
                                    File(_currentPath),
                                    key: ValueKey(_currentPath),
                                    fit: BoxFit.contain,
                                    errorBuilder: (_, __, ___) => const Center(
                                      child: Icon(Icons.broken_image_outlined,
                                          color: Colors.white54, size: 48),
                                    ),
                                  ),
                                ),
                                if (_editing)
                                  CustomPaint(
                                    painter: _EditorOverlayPainter(
                                      paintAnnotations: _paintAnnotations,
                                      cropRect: _tool == _EditTool.crop
                                          ? _cropRect
                                          : null,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),

              // 底部工具栏：编辑模式 or 微信风格「编辑 | ○ 原图 | 发送」栏
              if (_editing)
                _buildEditToolbar(context)
              else
                _buildWeChatSendBar(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildWeChatSendBar() {
    return Container(
      key: const ValueKey('wx-image-send-bar'),
      color: const Color(0xFF191919),
      padding: const EdgeInsets.fromLTRB(18, 12, 16, 14),
      child: Row(
        children: [
          GestureDetector(
            onTap: _saving ? null : _enterEditMode,
            behavior: HitTestBehavior.opaque,
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 6, horizontal: 4),
              child: Text(
                '编辑',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
          const Spacer(),
          if (widget.allowOriginal)
            GestureDetector(
              key: const ValueKey('wx-original-toggle'),
              onTap: () => setState(() => _sendOriginal = !_sendOriginal),
              behavior: HitTestBehavior.opaque,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 140),
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _sendOriginal
                            ? const Color(0xFF07C160)
                            : Colors.transparent,
                        border: Border.all(
                          color: _sendOriginal
                              ? const Color(0xFF07C160)
                              : Colors.white54,
                          width: 1.6,
                        ),
                      ),
                      child: _sendOriginal
                          ? const Icon(Icons.check_rounded,
                              size: 14, color: Colors.white)
                          : null,
                    ),
                    const SizedBox(width: 7),
                    Text(
                      _sendOriginal
                          ? '原图 (${_fmtBytes(_currentSize)})'
                          : '原图',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          const Spacer(),
          FilledButton(
            key: const ValueKey('wx-image-send-btn'),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF07C160),
              foregroundColor: Colors.white,
              minimumSize: const Size(74, 36),
              padding: const EdgeInsets.symmetric(horizontal: 18),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            onPressed: _saving ? null : _sendNow,
            child: const Text(
              '发送',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEditToolbar(BuildContext context) {
    Widget toolIcon(IconData icon, String label, _EditTool kind,
        {VoidCallback? onTap}) {
      final active = _tool == kind;
      return GestureDetector(
        onTap: onTap ?? () => setState(() => _tool = kind),
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 24,
                color: active ? const Color(0xFF07C160) : Colors.white,
              ),
              const SizedBox(height: 3),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  color: active ? const Color(0xFF07C160) : Colors.white70,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      color: const Color(0xFF191919),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_tool == _EditTool.brush || _tool == _EditTool.text)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (final c in _palette)
                    GestureDetector(
                      onTap: () => setState(() => _brushColor = c),
                      child: Container(
                        width: _brushColor == c ? 26 : 22,
                        height: _brushColor == c ? 26 : 22,
                        margin: const EdgeInsets.symmetric(horizontal: 8),
                        decoration: BoxDecoration(
                          color: c,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: _brushColor == c
                                ? Colors.white
                                : Colors.white38,
                            width: _brushColor == c ? 2.5 : 1.2,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          if (_tool == _EditTool.crop)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: LayoutBuilder(builder: (ctx, _) {
                final sz = MediaQuery.sizeOf(ctx);
                Widget ratioBtn(String label, double? aspect) => Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: const BorderSide(color: Colors.white30),
                          minimumSize: const Size(52, 30),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        onPressed: () => _setCropAspect(aspect, sz),
                        child: Text(label, style: const TextStyle(fontSize: 12)),
                      ),
                    );
                return Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    ratioBtn('还原', null),
                    ratioBtn('1:1', 1.0),
                    ratioBtn('4:3', 4 / 3),
                    ratioBtn('16:9', 16 / 9),
                  ],
                );
              }),
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              toolIcon(Icons.edit_rounded, '画笔', _EditTool.brush),
              toolIcon(Icons.grid_on_rounded, '马赛克', _EditTool.mosaic),
              toolIcon(Icons.title_rounded, '文字', _EditTool.text,
                  onTap: _promptAddText),
              toolIcon(Icons.rotate_90_degrees_cw_rounded, '旋转', _EditTool.none,
                  onTap: () => setState(() {
                        _quarterTurns = (_quarterTurns + 1) % 4;
                        _undoStack.add('rotate');
                      })),
              toolIcon(Icons.crop_rounded, '裁剪', _EditTool.crop,
                  onTap: () => setState(() {
                        _tool = _EditTool.crop;
                        if (_cropRect == const Rect.fromLTWH(0, 0, 1, 1)) {
                          _cropRect = const Rect.fromLTWH(0.08, 0.08, 0.84, 0.84);
                        }
                      })),
            ],
          ),
        ],
      ),
    );
  }
}

class _EditorOverlayPainter extends CustomPainter {
  final void Function(Canvas canvas, Size size) paintAnnotations;
  final Rect? cropRect;

  _EditorOverlayPainter({
    required this.paintAnnotations,
    this.cropRect,
  });

  @override
  void paint(Canvas canvas, Size size) {
    paintAnnotations(canvas, size);
    if (cropRect != null) {
      final r = Rect.fromLTRB(
        cropRect!.left * size.width,
        cropRect!.top * size.height,
        cropRect!.right * size.width,
        cropRect!.bottom * size.height,
      );
      final scrim = Paint()..color = Colors.black.withValues(alpha: 0.56);
      canvas.drawRect(Rect.fromLTRB(0, 0, size.width, r.top), scrim);
      canvas.drawRect(Rect.fromLTRB(0, r.bottom, size.width, size.height), scrim);
      canvas.drawRect(Rect.fromLTRB(0, r.top, r.left, r.bottom), scrim);
      canvas.drawRect(Rect.fromLTRB(r.right, r.top, size.width, r.bottom), scrim);

      final border = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6;
      canvas.drawRect(r, border);

      // 九宫格辅助线
      final grid = Paint()
        ..color = Colors.white.withValues(alpha: 0.35)
        ..strokeWidth = 0.7;
      for (var i = 1; i <= 2; i++) {
        final x = r.left + r.width * i / 3;
        final y = r.top + r.height * i / 3;
        canvas.drawLine(Offset(x, r.top), Offset(x, r.bottom), grid);
        canvas.drawLine(Offset(r.left, y), Offset(r.right, y), grid);
      }

      // 四角粗白色拖拽手柄
      final handle = Paint()
        ..color = Colors.white
        ..strokeWidth = 3.5
        ..strokeCap = StrokeCap.square;
      const len = 18.0;
      canvas.drawLine(r.topLeft, r.topLeft + const Offset(len, 0), handle);
      canvas.drawLine(r.topLeft, r.topLeft + const Offset(0, len), handle);
      canvas.drawLine(r.topRight, r.topRight + const Offset(-len, 0), handle);
      canvas.drawLine(r.topRight, r.topRight + const Offset(0, len), handle);
      canvas.drawLine(r.bottomLeft, r.bottomLeft + const Offset(len, 0), handle);
      canvas.drawLine(r.bottomLeft, r.bottomLeft + const Offset(0, -len), handle);
      canvas.drawLine(r.bottomRight, r.bottomRight + const Offset(-len, 0), handle);
      canvas.drawLine(r.bottomRight, r.bottomRight + const Offset(0, -len), handle);
    }
  }

  @override
  bool shouldRepaint(covariant _EditorOverlayPainter oldDelegate) => true;
}
