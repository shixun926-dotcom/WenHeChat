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

  String get wsBaseUrl {
    final trimmed = baseUrl.replaceAll(RegExp(r'/+$'), '');
    return trimmed
        .replaceFirst(RegExp(r'^https'), 'wss')
        .replaceFirst(RegExp(r'^http'), 'ws');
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
      if (Uri.parse(baseUrl).scheme != 'https') {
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

  Future<String> uploadImage(String filePath) async {
    try {
      final bytes = await File(filePath).readAsBytes();
      if (bytes.isEmpty) throw ApiException('请选择要上传的图片');
      if (bytes.length > 5 * 1024 * 1024) throw ApiException('图片不能超过 5MB');
      final detected = detectImageType(bytes, filePath);
      final request = http.MultipartRequest('POST', _uri('/api/chat/image'))
        ..headers['Authorization'] = store.token
        ..files.add(http.MultipartFile.fromBytes(
          'file',
          bytes,
          filename: 'chat.${detected.ext}',
          contentType: detected.mediaType,
        ));
      return _decode(await _send(request, 60))['url'] as String? ?? '';
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw ApiException('图片上传超时，请稍后重试');
    } catch (_) {
      throw ApiException('图片上传失败，请检查网络');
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
