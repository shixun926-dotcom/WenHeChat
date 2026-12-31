import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http_parser/http_parser.dart';

import 'config.dart';
import 'models.dart';
import 'store.dart';
import 'utils/sha256.dart';

class DownloadedImage {
  final Uint8List bytes;
  final String mimeType;
  final String sha256;
  final bool verified;

  const DownloadedImage({
    required this.bytes,
    required this.mimeType,
    required this.sha256,
    required this.verified,
  });
}

class ApiException implements Exception {
  final String message;
  ApiException(this.message);

  @override
  String toString() => message;
}

class ApiClient {
  final String baseUrl;
  final AuthStore store;

  ApiClient({required this.baseUrl, required this.store});

  static bool validProxy(String input) {
    if (input.isEmpty) return true;
    final match = RegExp(r'^([a-zA-Z0-9.-]+):([0-9]{1,5})$').firstMatch(input);
    return match != null &&
        int.parse(match[2]!) > 0 &&
        int.parse(match[2]!) <= 65535;
  }

  HttpClient transport() {
    final proxy = store.proxy;
    return HttpClient()
      ..connectionTimeout = const Duration(seconds: 12)
      ..findProxy = (_) => proxy.isEmpty ? 'DIRECT' : 'PROXY $proxy';
  }

  Future<http.Response> _send(http.BaseRequest request, int seconds) async {
    final client = IOClient(transport());
    request.followRedirects = false;
    try {
      return await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(Duration(seconds: seconds));
    } finally {
      client.close();
    }
  }

  /// 分片写入 Multipart 请求并上报真实上传进度（0.0 ~ 1.0），兼容代理与超时配置。
  Future<http.Response> _sendMultipartWithProgress(
    http.MultipartRequest request,
    int seconds, {
    void Function(double progress)? onProgress,
  }) async {
    if (onProgress == null) {
      return _send(request, seconds);
    }
    final client = transport();
    try {
      final totalBytes = request.contentLength;
      final bodyStream = request.finalize();
      final req = await client
          .openUrl(request.method, request.url)
          .timeout(const Duration(seconds: 20));
      req.followRedirects = false;
      request.headers.forEach((k, v) => req.headers.set(k, v));
      if (totalBytes > 0) {
        req.contentLength = totalBytes;
      }
      var sent = 0;
      var lastEmitMs = 0;
      var unflushed = 0;
      onProgress(0.02);
      const sliceSize = 64 * 1024;
      await for (final chunk in bodyStream) {
        if (chunk.length <= sliceSize) {
          req.add(chunk);
          sent += chunk.length;
          unflushed += chunk.length;
          if (unflushed >= 128 * 1024) {
            await req.flush();
            unflushed = 0;
          }
          final now = DateTime.now().millisecondsSinceEpoch;
          if (totalBytes > 0 && (now - lastEmitMs >= 45 || sent >= totalBytes)) {
            lastEmitMs = now;
            onProgress((sent / totalBytes).clamp(0.02, 0.99));
          }
        } else {
          for (var off = 0; off < chunk.length; off += sliceSize) {
            final end =
                (off + sliceSize < chunk.length) ? off + sliceSize : chunk.length;
            req.add(chunk.sublist(off, end));
            sent += (end - off);
            unflushed += (end - off);
            if (unflushed >= 128 * 1024 || end >= chunk.length) {
              await req.flush();
              unflushed = 0;
            }
            final now = DateTime.now().millisecondsSinceEpoch;
            if (totalBytes > 0 &&
                (now - lastEmitMs >= 45 || sent >= totalBytes)) {
              lastEmitMs = now;
              onProgress((sent / totalBytes).clamp(0.02, 0.99));
            }
          }
        }
      }
      final httpResp = await req.close().timeout(Duration(seconds: seconds));
      onProgress(1.0);
      final respBytes = await httpResp.fold<BytesBuilder>(
        BytesBuilder(copy: false),
        (b, chunk) => b..add(chunk),
      );
      final headers = <String, String>{};
      httpResp.headers.forEach((k, vals) {
        headers[k] = vals.join(', ');
      });
      return http.Response.bytes(
        respBytes.takeBytes(),
        httpResp.statusCode,
        headers: headers,
        request: request,
      );
    } finally {
      client.close(force: true);
    }
  }

  String get wsBaseUrl {
    final trimmed = baseUrl.replaceAll(RegExp(r'/+$'), '');
    return trimmed
        .replaceFirst(RegExp(r'^https'), 'wss')
        .replaceFirst(RegExp(r'^http'), 'ws');
  }

  Map<String, String> get authHeaders =>
      store.token.isEmpty ? const {} : {'Authorization': store.token};

  String resolveUrl(String pathOrUrl) {
    final trimmed = pathOrUrl.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    final base = baseUrl.replaceAll(RegExp(r'/+$'), '');
    return trimmed.startsWith('/') ? '$base$trimmed' : '$base/$trimmed';
  }

  Uri _uri(String path, [Map<String, dynamic>? query]) {
    final base = baseUrl.replaceAll(RegExp(r'/+$'), '');
    final queryParams =
        query?.map((key, value) => MapEntry(key, value.toString()));
    return Uri.parse('$base$path').replace(queryParameters: queryParams);
  }

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Object? body,
    Map<String, dynamic>? query,
    bool auth = true,
    String? admin,
  }) async {
    final headers = <String, String>{'Content-Type': 'application/json'};
    if (auth) headers['Authorization'] = store.token;
    if (admin != null) {
      final uri = Uri.parse(baseUrl);
      final isLocal = uri.scheme == 'http' &&
          (uri.host == '127.0.0.1' || uri.host == 'localhost');
      if (uri.scheme != 'https' && !isLocal) {
        throw ApiException('仅允许在 HTTPS 下管理权限');
      }
      headers['X-Chat-Admin-Token'] = admin;
    }
    late http.Response response;
    try {
      final request = http.Request(method, _uri(path, query))
        ..headers.addAll(headers)
        ..body = body == null ? '' : jsonEncode(body);
      response = await _send(request, 15);
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw ApiException('请求超时，请检查网络后重试');
    } catch (_) {
      throw ApiException('无法连接服务器，请检查网络或服务器地址');
    }
    return _decode(response);
  }

  Map<String, dynamic> _decode(http.Response response) {
    if (response.statusCode == 413) throw ApiException('文件超过服务器大小限制');
    if (response.statusCode == 401) {
      throw ApiException('登录已失效，请重新登录');
    }
    Map<String, dynamic> json;
    try {
      json =
          jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    } catch (_) {
      throw ApiException('服务器返回格式错误');
    }
    final code = (json['code'] as num?)?.toInt() ?? -1;
    if (code != 0) {
      throw ApiException(json['message'] as String? ?? '请求失败');
    }
    final data = json['data'];
    if (data is Map<String, dynamic>) return data;
    return <String, dynamic>{'value': data};
  }

  static bool isValidAccount(String input) {
    final s = input.trim();
    if (RegExp(r'^1[3-9]\d{9}$').hasMatch(s)) return true;
    return RegExp(r'^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$')
        .hasMatch(s);
  }

  /// 根据文件头魔数（兜底后缀）确定图片 MIME 类型与安全文件名，避免默认 application/octet-stream 被拒。
  static ({MediaType mediaType, String ext}) detectImageType(
      Uint8List bytes, String filePath) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return (mediaType: MediaType('image', 'jpeg'), ext: 'jpg');
    }
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return (mediaType: MediaType('image', 'png'), ext: 'png');
    }
    if (bytes.length >= 6 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38 &&
        (bytes[4] == 0x37 || bytes[4] == 0x39) &&
        bytes[5] == 0x61) {
      return (mediaType: MediaType('image', 'gif'), ext: 'gif');
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return (mediaType: MediaType('image', 'webp'), ext: 'webp');
    }
    final lower = filePath.toLowerCase();
    if (lower.endsWith('.png')) {
      return (mediaType: MediaType('image', 'png'), ext: 'png');
    }
    if (lower.endsWith('.gif')) {
      return (mediaType: MediaType('image', 'gif'), ext: 'gif');
    }
    if (lower.endsWith('.webp')) {
      return (mediaType: MediaType('image', 'webp'), ext: 'webp');
    }
    return (mediaType: MediaType('image', 'jpeg'), ext: 'jpg');
  }

  Future<void> _saveAuthResult(Map<String, dynamic> data, String account) async {
    final token = data['token'] as String? ?? '';
    final user = (data['user'] as Map<String, dynamic>?) ?? <String, dynamic>{};
    if (token.isEmpty) throw ApiException('登录响应缺少 token');
    await store.saveSession(
      token: token,
      pid: user['pid'] as String? ?? '',
      name: user['nickname'] as String? ?? '',
      baseUrl: baseUrl,
      avatarUrl: user['avatarUrl'] as String? ?? '',
    );
    await store.saveLastAccount(account);
  }

  Future<void> login(String account, String password) async {
    final data = await _request(
      'POST',
      '/api/auth/login',
      body: {'account': account, 'password': password},
      auth: false,
    );
    await _saveAuthResult(data, account);
  }

  Future<({String token, int targetX})> fetchCaptcha() async {
    final data = await _request('GET', '/api/auth/captcha', auth: false);
    final token = data['token'] as String? ?? '';
    final targetX = (data['targetX'] as num?)?.toInt() ?? 0;
    if (token.isEmpty) throw ApiException('滑动验证加载失败');
    return (token: token, targetX: targetX);
  }

  Future<void> sendCode(String account) async {
    await _request(
      'POST',
      '/api/auth/send-code',
      body: {'account': account},
      auth: false,
    );
  }

  Future<void> register({
    required String account,
    required String password,
    required String nickname,
    required String code,
    required String captchaToken,
    required int captchaX,
  }) async {
    final data = await _request(
      'POST',
      '/api/auth/register',
      body: {
        'account': account,
        'password': password,
        'nickname': nickname,
        'code': code,
        'captchaToken': captchaToken,
        'captchaX': captchaX,
      },
      auth: false,
    );
    await _saveAuthResult(data, account);
  }

  Future<void> resetPassword({
    required String account,
    required String code,
    required String newPassword,
  }) async {
    await _request(
      'POST',
      '/api/auth/reset-password',
      body: {
        'account': account,
        'code': code,
        'newPassword': newPassword,
      },
      auth: false,
    );
  }

  Future<bool> chatEnabled() async {
    final data = await _request('GET', '/api/chat/access');
    return data['enabled'] as bool? ?? false;
  }

  Future<List<Contact>> contacts(String query) async {
    final data =
        await _request('GET', '/api/chat/contacts', query: {'q': query});
    final value = data['value'] as List<dynamic>? ?? [];
    return value
        .map((e) => Contact.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<String> issueTicket() async {
    final data = await _request('POST', '/api/chat/ws-ticket');
    return data['ticket'] as String? ?? '';
  }

  Future<List<Conversation>> conversations() async {
    final data = await _request('GET', '/api/chat/conversations');
    final value = data['value'] as List<dynamic>? ?? [];
    return value
        .map((e) => Conversation.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<Conversation> createSingle(String pid) async {
    final data = await _request('POST', '/api/chat/conversations', body: {
      'type': 'single',
      'memberPids': [pid],
    });
    return Conversation.fromJson(data);
  }

  Future<Conversation> createGroup(String name, List<String> pids) async {
    final data = await _request('POST', '/api/chat/conversations', body: {
      'type': 'group',
      'name': name,
      'memberPids': pids,
    });
    return Conversation.fromJson(data);
  }

  Future<MessagePage> messages(int conversationId,
      {int? beforeId, int size = 50}) async {
    final query = <String, dynamic>{
      'conversationId': conversationId,
      'size': size,
    };
    if (beforeId != null) query['beforeId'] = beforeId;
    final data = await _request('GET', '/api/chat/messages', query: query);
    return MessagePage.fromJson(data);
  }

  Future<ChatMessage> sendText(int conversationId, String content,
      {String? clientMsgId, int? replyToId}) async {
    final body = <String, dynamic>{
      'conversationId': conversationId,
      'kind': 'text',
      'content': content,
      'clientMsgId': clientMsgId ?? newClientMsgId(),
    };
    if (replyToId != null && replyToId > 0) body['replyToId'] = replyToId;
    final data = await _request('POST', '/api/chat/messages', body: body);
    return ChatMessage.fromJson(data);
  }

  Future<ChatMessage> sendImage(int conversationId, String imageUrl,
      {String? clientMsgId, int? replyToId}) async {
    final body = <String, dynamic>{
      'conversationId': conversationId,
      'kind': 'image',
      'imageUrl': imageUrl,
      'clientMsgId': clientMsgId ?? newClientMsgId(),
    };
    if (replyToId != null && replyToId > 0) body['replyToId'] = replyToId;
    final data = await _request('POST', '/api/chat/messages', body: body);
    return ChatMessage.fromJson(data);
  }

  Future<ChatMessage> sendImageAsset(int conversationId, String imageAssetId,
      {String? clientMsgId, int? replyToId}) async {
    final body = <String, dynamic>{
      'conversationId': conversationId,
      'kind': 'image',
      'imageAssetId': imageAssetId,
      'clientMsgId': clientMsgId ?? newClientMsgId(),
    };
    if (replyToId != null && replyToId > 0) body['replyToId'] = replyToId;
    final data = await _request('POST', '/api/chat/messages', body: body);
    return ChatMessage.fromJson(data);
  }

  Future<ChatMessage> sendSticker(int conversationId, String imageUrl,
      {String? clientMsgId, int? replyToId}) async {
    final body = <String, dynamic>{
      'conversationId': conversationId,
      'kind': 'sticker',
      'imageUrl': imageUrl,
      'clientMsgId': clientMsgId ?? newClientMsgId(),
    };
    if (replyToId != null && replyToId > 0) body['replyToId'] = replyToId;
    final data = await _request('POST', '/api/chat/messages', body: body);
    return ChatMessage.fromJson(data);
  }

  Future<ChatMessage> sendVideo(int conversationId, String videoUrl,
      {int? durationSec, String? clientMsgId, int? replyToId}) async {
    final body = <String, dynamic>{
      'conversationId': conversationId,
      'kind': 'video',
      'imageUrl': videoUrl,
      'content': (durationSec != null && durationSec > 0) ? '$durationSec' : '',
      'clientMsgId': clientMsgId ?? newClientMsgId(),
    };
    if (replyToId != null && replyToId > 0) body['replyToId'] = replyToId;
    final data = await _request('POST', '/api/chat/messages', body: body);
    return ChatMessage.fromJson(data);
  }

  Future<ChatMessage> sendVoice(int conversationId, String voiceUrl,
      {required int durationSec, String? clientMsgId, int? replyToId}) async {
    final body = <String, dynamic>{
      'conversationId': conversationId,
      'kind': 'voice',
      'imageUrl': voiceUrl,
      'content': '${durationSec.clamp(1, 60)}',
      'clientMsgId': clientMsgId ?? newClientMsgId(),
    };
    if (replyToId != null && replyToId > 0) body['replyToId'] = replyToId;
    final data = await _request('POST', '/api/chat/messages', body: body);
    return ChatMessage.fromJson(data);
  }

  Future<List<StickerItem>> stickers() async {
    final data = await _request('GET', '/api/chat/stickers');
    final list = data['value'] as List<dynamic>? ?? const [];
    return list
        .map((e) => StickerItem.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<StickerItem> uploadSticker(String filePath, {String? name}) async {
    final bytes = await File(filePath).readAsBytes();
    if (bytes.isEmpty) throw ApiException('请选择要上传的表情图片');
    if (bytes.length > 5 * 1024 * 1024) throw ApiException('表情图片不能超过 5MB');
    final detected = detectImageType(bytes, filePath);
    final request = http.MultipartRequest('POST', _uri('/api/chat/stickers'))
      ..headers['Authorization'] = store.token
      ..files.add(http.MultipartFile.fromBytes(
        'file',
        bytes,
        filename: 'sticker.${detected.ext}',
        contentType: detected.mediaType,
      ));
    if (name != null && name.trim().isNotEmpty) {
      request.fields['name'] = name.trim();
    }
    return StickerItem.fromJson(_decode(await _send(request, 60)));
  }

  Future<StickerItem> saveStickerFromUrl(String imageUrl,
      {String? name}) async {
    final body = <String, dynamic>{'imageUrl': imageUrl};
    if (name != null && name.trim().isNotEmpty) body['name'] = name.trim();
    final data =
        await _request('POST', '/api/chat/stickers/from-url', body: body);
    return StickerItem.fromJson(data);
  }

  Future<void> deleteSticker(int id) async {
    await _request('DELETE', '/api/chat/stickers/$id');
  }

  Future<Conversation> conversationDetail(int id) async {
    final data = await _request('GET', '/api/chat/conversations/$id');
    return Conversation.fromJson(data);
  }

  Future<Conversation> updateGroup(
    int id, {
    String? name,
    String? announcement,
    bool? inviteConfirm,
  }) async {
    final body = <String, dynamic>{};
    if (name != null) body['name'] = name;
    if (announcement != null) body['announcement'] = announcement;
    if (inviteConfirm != null) body['inviteConfirm'] = inviteConfirm;
    final data =
        await _request('PUT', '/api/chat/conversations/$id/group', body: body);
    return Conversation.fromJson(data);
  }

  Future<Conversation> updateConversationPreferences(
    int id, {
    String? nicknameInGroup,
    String? remark,
    bool? muted,
    bool? pinned,
    bool? savedToContacts,
    bool? showMemberNicknames,
  }) async {
    final body = <String, dynamic>{};
    if (nicknameInGroup != null) body['nicknameInGroup'] = nicknameInGroup;
    if (remark != null) body['remark'] = remark;
    if (muted != null) body['muted'] = muted;
    if (pinned != null) body['pinned'] = pinned;
    if (savedToContacts != null) body['savedToContacts'] = savedToContacts;
    if (showMemberNicknames != null) {
      body['showMemberNicknames'] = showMemberNicknames;
    }
    final data = await _request(
        'PUT', '/api/chat/conversations/$id/preferences',
        body: body);
    return Conversation.fromJson(data);
  }

  Future<Conversation> addGroupMembers(int id, List<String> memberPids) async {
    final data = await _request('POST', '/api/chat/conversations/$id/members',
        body: {'memberPids': memberPids});
    return Conversation.fromJson(data);
  }

  Future<Conversation> removeGroupMember(int id, String pid) async {
    final data = await _request(
        'DELETE', '/api/chat/conversations/$id/members/${Uri.encodeComponent(pid)}');
    return Conversation.fromJson(data);
  }

  Future<Conversation> clearConversationHistory(int id) async {
    final data = await _request('POST', '/api/chat/conversations/$id/clear',
        body: const {});
    return Conversation.fromJson(data);
  }

  Future<void> leaveGroup(int id) async {
    await _request('POST', '/api/chat/conversations/$id/leave', body: const {});
  }

  Future<ChatMessage> recallMessage(int messageId) async {
    final data = await _request('POST', '/api/chat/messages/$messageId/recall');
    return ChatMessage.fromJson(data);
  }

  Future<void> markRead(int conversationId, int messageId) async {
    await _request('POST', '/api/chat/read', body: {
      'conversationId': conversationId,
      'messageId': messageId,
    });
  }

  /// 分层高清图片上传：直接以原始字节流上传至 POST /api/images，原图模式下严禁本地重编码。
  Future<String> uploadImageAsset(
    String filePath, {
    required bool originalMode,
    required String clientRequestId,
    void Function(double progress)? onProgress,
  }) async {
    try {
      final file = File(filePath);
      final size = await file.length();
      if (size <= 0) throw ApiException('请选择要上传的图片');
      if (size > 20 * 1024 * 1024) throw ApiException('图片大小不能超过 20 MB');
      final bytes = await file.readAsBytes();
      final detected = detectImageType(bytes, filePath);
      final baseName = filePath.split(RegExp(r'[/\\]')).last;
      final fileName = baseName.isNotEmpty ? baseName : 'photo.${detected.ext}';
      final request = http.MultipartRequest('POST', _uri('/api/images'))
        ..headers['Authorization'] = store.token
        ..fields['mode'] = originalMode ? 'ORIGINAL' : 'NORMAL'
        ..fields['clientRequestId'] = clientRequestId
        ..files.add(http.MultipartFile.fromBytes(
          'file',
          bytes,
          filename: fileName,
          contentType: detected.mediaType,
        ));
      final data = _decode(await _sendMultipartWithProgress(
        request,
        120,
        onProgress: onProgress,
      ));
      final id = data['imageId'] as String? ?? '';
      if (id.isEmpty) throw ApiException('服务端未返回图片资源 ID');
      return id;
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw ApiException('图片上传超时，请稍后重试');
    } catch (_) {
      throw ApiException('图片上传失败，请检查网络');
    }
  }

  /// 轮询查询图片衍生版本处理状态，直至 READY 或失败。
  Future<Map<String, dynamic>> waitForImageAssetReady(
    String imageId, {
    Duration timeout = const Duration(seconds: 45),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final data = await _request('GET', '/api/images/$imageId');
      final st = (data['status'] as String? ?? '').toUpperCase();
      if (st == 'READY') return data;
      if (st == 'FAILED') {
        final code = data['failureCode'] as String? ?? 'FAILED';
        throw ApiException('图片处理失败（$code）');
      }
      await Future.delayed(const Duration(milliseconds: 260));
    }
    throw ApiException('图片处理超时，请稍后重试');
  }

  /// 授权流式下载图片指定版本，并可选执行真实的 SHA-256 完整性校验。
  Future<DownloadedImage> downloadImageVariant(
    String pathOrUrl, {
    String? expectedSha256,
    bool verifySha256 = false,
    void Function(int received, int total)? onProgress,
  }) async {
    final full = resolveUrl(pathOrUrl);
    if (full.isEmpty) throw ApiException('无效的图片地址');
    final client = transport();
    try {
      final req = await client
          .getUrl(Uri.parse(full))
          .timeout(const Duration(seconds: 20));
      req.followRedirects = false;
      if (store.token.isNotEmpty) {
        req.headers.set('Authorization', store.token);
      }
      final resp = await req.close().timeout(const Duration(seconds: 60));
      if (resp.statusCode == 401) throw ApiException('登录已失效，请重新登录');
      if (resp.statusCode == 403) throw ApiException('无权访问该图片');
      if (resp.statusCode == 404) throw ApiException('图片版本不可用');
      if (resp.statusCode != 200) {
        throw ApiException('图片下载失败（HTTP ${resp.statusCode}）');
      }
      final total = resp.contentLength > 0 ? resp.contentLength : 0;
      final builder = BytesBuilder(copy: false);
      var received = 0;
      await for (final chunk in resp) {
        builder.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      final bytes = builder.takeBytes();
      if (bytes.isEmpty) throw ApiException('图片内容为空');
      final serverSha = (resp.headers.value('x-image-sha256') ?? '').trim().toLowerCase();
      final mime = resp.headers.contentType?.mimeType ?? 'application/octet-stream';
      var actualSha = serverSha;
      var verified = false;
      if (verifySha256) {
        actualSha = sha256Hex(bytes);
        final expect = (expectedSha256 ?? serverSha).trim().toLowerCase();
        if (expect.isNotEmpty && actualSha != expect) {
          throw ApiException('原图完整性校验失败（SHA-256 不一致），请重新下载');
        }
        verified = expect.isNotEmpty && actualSha == expect;
      }
      return DownloadedImage(
        bytes: bytes,
        mimeType: mime,
        sha256: actualSha,
        verified: verified,
      );
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw ApiException('图片下载超时，请稍后重试');
    } catch (_) {
      throw ApiException('图片下载失败，请检查网络');
    } finally {
      client.close(force: true);
    }
  }

  Future<String> uploadImage(
    String filePath, {
    void Function(double progress)? onProgress,
  }) async {
    try {
      final bytes = await File(filePath).readAsBytes();
      if (bytes.isEmpty) throw ApiException('请选择要上传的图片');
      if (bytes.length > 10 * 1024 * 1024) throw ApiException('图片不能超过 10MB');
      final detected = detectImageType(bytes, filePath);
      final request = http.MultipartRequest('POST', _uri('/api/chat/image'))
        ..headers['Authorization'] = store.token
        ..files.add(http.MultipartFile.fromBytes(
          'file',
          bytes,
          filename: 'chat.${detected.ext}',
          contentType: detected.mediaType,
        ));
      return _decode(await _sendMultipartWithProgress(
            request,
            90,
            onProgress: onProgress,
          ))['url'] as String? ??
          '';
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw ApiException('图片上传超时，请稍后重试');
    } catch (_) {
      throw ApiException('图片上传失败，请检查网络');
    }
  }

  Future<String> uploadVideo(
    String filePath, {
    void Function(double progress)? onProgress,
  }) async {
    try {
      final bytes = await File(filePath).readAsBytes();
      if (bytes.isEmpty) throw ApiException('请选择要上传的视频');
      if (bytes.length > 25 * 1024 * 1024) throw ApiException('视频不能超过 25MB');
      final isWebm = bytes.length >= 4 &&
          bytes[0] == 0x1A &&
          bytes[1] == 0x45 &&
          bytes[2] == 0xDF &&
          bytes[3] == 0xA3;
      final ext = isWebm ? 'webm' : 'mp4';
      final mediaType = MediaType('video', ext);
      final request = http.MultipartRequest('POST', _uri('/api/chat/video'))
        ..headers['Authorization'] = store.token
        ..files.add(http.MultipartFile.fromBytes(
          'file',
          bytes,
          filename: 'video.$ext',
          contentType: mediaType,
        ));
      return _decode(await _sendMultipartWithProgress(
            request,
            120,
            onProgress: onProgress,
          ))['url'] as String? ??
          '';
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw ApiException('视频上传超时，请稍后重试');
    } catch (_) {
      throw ApiException('视频上传失败，请检查网络');
    }
  }

  Future<String> uploadVoice(
    String filePath, {
    void Function(double progress)? onProgress,
  }) async {
    try {
      final bytes = await File(filePath).readAsBytes();
      if (bytes.isEmpty) throw ApiException('语音内容为空');
      if (bytes.length > 10 * 1024 * 1024) throw ApiException('语音不能超过 10MB');
      final isWebm = bytes.length >= 4 &&
          bytes[0] == 0x1A &&
          bytes[1] == 0x45 &&
          bytes[2] == 0xDF &&
          bytes[3] == 0xA3;
      final ext = isWebm ? 'webm' : 'm4a';
      final mediaType = MediaType('audio', isWebm ? 'webm' : 'mp4');
      final request = http.MultipartRequest('POST', _uri('/api/chat/voice'))
        ..headers['Authorization'] = store.token
        ..files.add(http.MultipartFile.fromBytes(
          'file',
          bytes,
          filename: 'voice.$ext',
          contentType: mediaType,
        ));
      return _decode(await _sendMultipartWithProgress(
            request,
            60,
            onProgress: onProgress,
          ))['url'] as String? ??
          '';
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw ApiException('语音上传超时，请稍后重试');
    } catch (_) {
      throw ApiException('语音上传失败，请检查网络');
    }
  }

  Future<void> logout() async {
    await _request('POST', '/api/auth/logout');
  }

  Future<void> registerPushDevice({
    required String tokenKind,
    required String deviceToken,
    required String environment,
  }) async {
    await _request('POST', '/api/chat/push/devices', body: {
      'platform': 'ios',
      'tokenKind': tokenKind,
      'deviceToken': deviceToken,
      'environment': environment,
    });
  }

  Future<void> unregisterPushDevice({
    String? tokenKind,
    String? deviceToken,
  }) async {
    final query = <String, dynamic>{};
    if (tokenKind != null && tokenKind.isNotEmpty) {
      query['tokenKind'] = tokenKind;
    }
    if (deviceToken != null && deviceToken.isNotEmpty) {
      query['deviceToken'] = deviceToken;
    }
    await _request(
      'DELETE',
      '/api/chat/push/devices',
      query: query.isEmpty ? null : query,
    );
  }

  Future<List<dynamic>> iceServers() async {
    final data = await _request('GET', '/api/chat/rtc');
    return data['value'] as List<dynamic>? ?? [];
  }

  Future<UpdateInfo> checkUpdate() async {
    final platform = Platform.isIOS ? 'ios' : 'android';
    final data = await _request(
      'GET',
      '/api/chat/update',
      auth: false,
      query: {
        'platform': platform,
        'currentVersion': AppConfig.version,
        'build': AppConfig.buildNumber,
      },
    );
    return UpdateInfo.fromJson(data);
  }

  Future<UserProfile> myProfile() async {
    final data = await _request('GET', '/api/chat/profile');
    final profile = UserProfile.fromJson(data);
    await store.saveProfileMeta(
      name: profile.name,
      avatarUrl: profile.avatarUrl ?? '',
      bio: profile.bio ?? '',
      gender: profile.gender ?? '',
      region: profile.region ?? '',
    );
    return profile;
  }

  Future<UserProfile> userProfile(String pid) async {
    final data =
        await _request('GET', '/api/chat/profile/${Uri.encodeComponent(pid)}');
    return UserProfile.fromJson(data);
  }

  Future<UserProfile> updateProfile({
    String? nickname,
    String? bio,
    String? gender,
    String? region,
  }) async {
    final body = <String, dynamic>{};
    if (nickname != null) body['nickname'] = nickname;
    if (bio != null) body['bio'] = bio;
    if (gender != null) body['gender'] = gender;
    if (region != null) body['region'] = region;
    final data = await _request('POST', '/api/chat/profile', body: body);
    final profile = UserProfile.fromJson(data);
    await store.saveProfileMeta(
      name: profile.name,
      avatarUrl: profile.avatarUrl ?? '',
      bio: profile.bio ?? '',
      gender: profile.gender ?? '',
      region: profile.region ?? '',
    );
    return profile;
  }

  Future<String> uploadAvatar(String filePath) async {
    try {
      final bytes = await File(filePath).readAsBytes();
      if (bytes.isEmpty) throw ApiException('请选择要上传的图片');
      if (bytes.length > 2 * 1024 * 1024) throw ApiException('头像不能超过 2MB');
      final detected = detectImageType(bytes, filePath);
      final request = http.MultipartRequest('POST', _uri('/api/auth/avatar'))
        ..headers['Authorization'] = store.token
        ..files.add(http.MultipartFile.fromBytes(
          'file',
          bytes,
          filename: 'avatar.${detected.ext}',
          contentType: detected.mediaType,
        ));
      final data = _decode(await _send(request, 60));
      final url = data['avatarUrl'] as String? ?? '';
      if (url.isNotEmpty) await store.setAvatar(url);
      return url;
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw ApiException('头像上传超时，请稍后重试');
    } catch (_) {
      throw ApiException('头像上传失败，请检查网络');
    }
  }

  Future<void> setName(String nickname) async {
    await updateProfile(nickname: nickname);
  }

  Future<bool> restricted() async {
    final data = await _request('GET', '/api/chat/access');
    return data['restricted'] == true;
  }

  Future<List<Contact>> whitelist(String token) async {
    final data = await _request('GET', '/api/chat/admin/whitelist',
        admin: token, auth: false);
    return (data['value'] as List).map((row) => Contact.fromJson(row)).toList();
  }

  Future<void> authorize(String token, String value,
      {bool remove = false}) async {
    await _request(remove ? 'DELETE' : 'POST', '/api/chat/admin/whitelist',
        admin: token,
        auth: false,
        body: remove ? null : {'account': value},
        query: remove ? {'pid': value} : null);
  }

  Future<List<OrgGroup>> orgGroups() async {
    final data = await _request('GET', '/api/chat/org-groups');
    final list = data['value'] as List? ?? const [];
    return list
        .map((row) => OrgGroup.fromJson(row as Map<String, dynamic>))
        .toList();
  }

  Future<List<OrgGroup>> adminOrgGroups(String token) async {
    final data = await _request('GET', '/api/chat/admin/org-groups',
        admin: token, auth: false);
    final list = data['value'] as List? ?? const [];
    return list
        .map((row) => OrgGroup.fromJson(row as Map<String, dynamic>))
        .toList();
  }

  Future<OrgGroup> adminCreateOrgGroup(String token, String name) async {
    final data = await _request('POST', '/api/chat/admin/org-groups',
        admin: token, auth: false, body: {'name': name});
    return OrgGroup.fromJson(data);
  }

  Future<OrgGroup> adminRenameOrgGroup(
      String token, int id, String name) async {
    final data = await _request('PUT', '/api/chat/admin/org-groups/$id',
        admin: token, auth: false, body: {'name': name});
    return OrgGroup.fromJson(data);
  }

  Future<List<OrgGroup>> adminReorderOrgGroups(
      String token, List<int> groupIds) async {
    final data = await _request('PUT', '/api/chat/admin/org-groups/reorder',
        admin: token, auth: false, body: {'groupIds': groupIds});
    final list = data['value'] as List? ?? const [];
    return list
        .map((row) => OrgGroup.fromJson(row as Map<String, dynamic>))
        .toList();
  }

  Future<List<OrgGroup>> adminSortOrgGroupsByInitial(String token) async {
    final data = await _request('POST', '/api/chat/admin/org-groups/sort-alpha',
        admin: token, auth: false, body: const {});
    final list = data['value'] as List? ?? const [];
    return list
        .map((row) => OrgGroup.fromJson(row as Map<String, dynamic>))
        .toList();
  }

  Future<void> adminDeleteOrgGroup(String token, int id) async {
    await _request('DELETE', '/api/chat/admin/org-groups/$id',
        admin: token, auth: false);
  }

  Future<List<AdminUser>> adminUsers(String token, {String q = ''}) async {
    final data = await _request('GET', '/api/chat/admin/users',
        admin: token,
        auth: false,
        query: q.trim().isEmpty ? null : {'q': q.trim()});
    final list = data['value'] as List? ?? const [];
    return list
        .map((row) => AdminUser.fromJson(row as Map<String, dynamic>))
        .toList();
  }

  Future<AdminUser> adminAssignUserGroup(
      String token, String pid, int? groupId) async {
    final data = await _request(
        'PUT', '/api/chat/admin/users/${Uri.encodeComponent(pid)}/group',
        admin: token, auth: false, body: {'groupId': groupId});
    return AdminUser.fromJson(data);
  }

  Future<void> adminDeactivateUser(String token, String pid) async {
    await _request(
        'DELETE', '/api/chat/admin/users/${Uri.encodeComponent(pid)}',
        admin: token, auth: false);
  }

  Future<ChatMessage> sendFile(int id, String name, Uint8List bytes,
      {int? replyToId}) async {
    final fields = <String, String>{
      'conversationId': '$id',
      'clientMsgId': newClientMsgId(),
    };
    if (replyToId != null && replyToId > 0) {
      fields['replyToId'] = '$replyToId';
    }
    final request = http.MultipartRequest('POST', _uri('/api/chat/files'))
      ..headers['Authorization'] = store.token
      ..fields.addAll(fields)
      ..files.add(http.MultipartFile.fromBytes('file', bytes, filename: name));
    return ChatMessage.fromJson(_decode(await _send(request, 120)));
  }

  Future<Uint8List> download(int id) async {
    final request = http.Request('GET', _uri('/api/chat/files/$id'))
      ..headers['Authorization'] = store.token;
    final result = await _send(request, 120);
    if (result.statusCode != 200) _decode(result);
    if (!(result.headers['content-type']
            ?.startsWith('application/octet-stream') ??
        false)) {
      throw ApiException('文件响应格式不正确');
    }
    return result.bodyBytes;
  }

  static String newClientMsgId() {
    final random = Random().nextInt(100000).toString().padLeft(5, '0');
    return '${DateTime.now().microsecondsSinceEpoch}-$random';
  }
}
