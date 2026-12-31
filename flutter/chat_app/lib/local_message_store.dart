import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'chat_socket.dart';
import 'models.dart';

class LocalSearchHit {
  final int conversationId;
  final ChatMessage message;
  final String snippet;
  final List<String> tokens;

  const LocalSearchHit({
    required this.conversationId,
    required this.message,
    required this.snippet,
    required this.tokens,
  });
}

/// 本地消息持久化缓存与离线全文搜索引擎（按账号隔离，支持多关键词 AND 检索与撤回同步清理）。
class LocalMessageStore {
  final String accountKey;
  final bool inMemoryOnly;
  final String? customDirPath;

  static const int _maxPerConversation = 2000;

  final Map<int, Map<int, ChatMessage>> _byConv = {};
  bool _initialized = false;
  Timer? _flushTimer;
  String? _resolvedDir;

  LocalMessageStore({
    required this.accountKey,
    this.inMemoryOnly = false,
    this.customDirPath,
  });

  static String safeKey(String baseUrl, String myPid) {
    final raw = '${baseUrl.trim().toLowerCase()}|${myPid.trim()}';
    var hash = 0x811c9dc5;
    for (final code in raw.codeUnits) {
      hash ^= code;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  Future<String?> _dirPath() async {
    if (inMemoryOnly) return null;
    if (customDirPath != null) return customDirPath;
    if (_resolvedDir != null) return _resolvedDir;
    if (Platform.isAndroid) {
      try {
        final dir = await ChatSocket.device.invokeMethod<String>('appDataDir');
        if (dir != null && dir.isNotEmpty) {
          _resolvedDir = dir;
          return dir;
        }
      } catch (_) {}
    }
    _resolvedDir = Directory.systemTemp.path;
    return _resolvedDir;
  }

  Future<File?> _cacheFile() async {
    final dir = await _dirPath();
    if (dir == null || dir.isEmpty) return null;
    return File('$dir${Platform.pathSeparator}wenhe_msg_index_$accountKey.json');
  }

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    final file = await _cacheFile();
    if (file == null || !await file.exists()) return;
    try {
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      final convs = decoded['conversations'];
      if (convs is! Map<String, dynamic>) return;
      for (final entry in convs.entries) {
        final convId = int.tryParse(entry.key);
        if (convId == null || entry.value is! List) continue;
        final map = _byConv.putIfAbsent(convId, () => <int, ChatMessage>{});
        for (final item in entry.value as List) {
          if (item is Map<String, dynamic>) {
            final msg = ChatMessage.fromJson(item);
            if (msg.id > 0) map[msg.id] = msg;
          }
        }
      }
    } catch (_) {
      // 索引损坏时静默重建，不阻塞聊天主流程。
    }
  }

  bool hasConversation(int convId) => (_byConv[convId]?.isNotEmpty ?? false);

  int get totalMessageCount =>
      _byConv.values.fold<int>(0, (sum, m) => sum + m.length);

  List<ChatMessage> messagesFor(int convId) {
    final map = _byConv[convId];
    if (map == null || map.isEmpty) return const [];
    final list = map.values.toList()..sort((a, b) => a.id.compareTo(b.id));
    return list;
  }

  void upsert(int convId, Iterable<ChatMessage> messages) {
    var changed = false;
    final map = _byConv.putIfAbsent(convId, () => <int, ChatMessage>{});
    for (final msg in messages) {
      if (msg.id <= 0) continue;
      map[msg.id] = msg;
      changed = true;
    }
    if (!changed) return;
    if (map.length > _maxPerConversation) {
      final sortedIds = map.keys.toList()..sort();
      final dropCount = map.length - _maxPerConversation;
      for (var i = 0; i < dropCount; i++) {
        map.remove(sortedIds[i]);
      }
    }
    _scheduleFlush();
  }

  void clearConversation(int convId) {
    if (_byConv.remove(convId) != null) {
      _scheduleFlush();
    }
  }

  void markRecalled(int convId, int messageId, DateTime? recalledAt) {
    final map = _byConv[convId];
    if (map == null) return;
    var changed = false;
    final existing = map[messageId];
    if (existing != null) {
      map[messageId] = existing.copyWith(
        content: '',
        clearImageUrl: true,
        recalled: true,
        recalledAt: recalledAt ?? DateTime.now(),
      );
      changed = true;
    }
    // 同步更新所有引用该消息的预览
    for (final entry in map.entries.toList()) {
      final m = entry.value;
      if (m.replyTo != null && m.replyTo!.id == messageId && !m.replyTo!.recalled) {
        map[entry.key] = m.copyWith(
          replyTo: m.replyTo!.copyWith(content: '', recalled: true),
        );
        changed = true;
      }
    }
    if (changed) _scheduleFlush();
  }

  List<LocalSearchHit> search(
    String rawQuery, {
    int? conversationId,
    int limit = 80,
  }) {
    final tokens = rawQuery
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return const [];

    final hits = <LocalSearchHit>[];
    final convIds = conversationId != null
        ? [conversationId]
        : _byConv.keys.toList();

    for (final cid in convIds) {
      final map = _byConv[cid];
      if (map == null) continue;
      for (final msg in map.values) {
        if (msg.id <= 0 || msg.recalled || msg.kind == 'system') continue;
        final text = msg.kind == 'image'
            ? '[图片] ${msg.content}'
            : (msg.kind == 'sticker'
                ? '[动画表情]'
                : (msg.kind == 'video'
                    ? '[视频]'
                    : (msg.kind == 'file' ? '[文件] ${msg.content}' : msg.content)));
        final hay = '${text.toLowerCase()} ${msg.senderName.toLowerCase()}';
        var matched = true;
        for (final token in tokens) {
          if (!hay.contains(token)) {
            matched = false;
            break;
          }
        }
        if (!matched) continue;
        hits.add(LocalSearchHit(
          conversationId: cid,
          message: msg,
          snippet: buildSnippet(text, tokens.first),
          tokens: tokens,
        ));
      }
    }

    hits.sort((a, b) {
      final ta = a.message.createdAt?.millisecondsSinceEpoch ?? 0;
      final tb = b.message.createdAt?.millisecondsSinceEpoch ?? 0;
      if (tb != ta) return tb.compareTo(ta);
      return b.message.id.compareTo(a.message.id);
    });
    if (hits.length > limit) return hits.sublist(0, limit);
    return hits;
  }

  static String buildSnippet(String text, String token, {int maxLen = 72}) {
    final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (clean.length <= maxLen) return clean;
    final idx = clean.toLowerCase().indexOf(token.toLowerCase());
    if (idx < 0 || idx < maxLen ~/ 2) {
      return '${clean.substring(0, maxLen)}…';
    }
    final start = (idx - 18).clamp(0, clean.length);
    final end = (start + maxLen).clamp(start, clean.length);
    final prefix = start > 0 ? '…' : '';
    final suffix = end < clean.length ? '…' : '';
    return '$prefix${clean.substring(start, end)}$suffix';
  }

  void _scheduleFlush() {
    if (inMemoryOnly) return;
    _flushTimer?.cancel();
    _flushTimer = Timer(const Duration(milliseconds: 600), () {
      unawaited(flushNow());
    });
  }

  Future<void> flushNow() async {
    _flushTimer?.cancel();
    final file = await _cacheFile();
    if (file == null) return;
    try {
      final payload = <String, dynamic>{
        'v': 1,
        'conversations': {
          for (final entry in _byConv.entries)
            '${entry.key}': entry.value.values.map((m) => m.toJson()).toList(),
        },
      };
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(jsonEncode(payload));
      await tmp.rename(file.path);
    } catch (_) {}
  }

  Future<void> clearCurrent() async {
    _flushTimer?.cancel();
    _byConv.clear();
    final file = await _cacheFile();
    if (file != null && await file.exists()) {
      try {
        await file.delete();
      } catch (_) {}
    }
  }

  void dispose() {
    _flushTimer?.cancel();
  }
}
