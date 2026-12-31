import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

import 'package:chat_app/api.dart';
import 'package:chat_app/chat_socket.dart';
import 'package:chat_app/local_message_store.dart';
import 'package:chat_app/models.dart';
import 'package:chat_app/store.dart';
import 'package:chat_app/utils/qr_payload.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('validate HTTP proxy before creating a connection', () {
    for (final good in ['', 'proxy.office:3128', '127.0.0.1:8080']) {
      expect(ApiClient.validProxy(good), isTrue);
    }
    for (final bad in ['proxy', 'a:0', 'b:65536', 'a:80;DIRECT', 'a@b:80']) {
      expect(ApiClient.validProxy(bad), isFalse);
    }
  });

  test('proxy, notification settings and logout', () async {
    SharedPreferences.setMockInitialValues({});
    final store = AuthStore();
    await store.init();
    expect(store.alerts, isFalse);
    await store.setAlerts(true);
    await store.setProxy('localhost:8000');
    await store.saveSession(
        token: 't', pid: 'a', name: 'Alice', baseUrl: 'https://example.org');
    final client = ApiClient(baseUrl: store.baseUrl, store: store);
    expect(client.wsBaseUrl, 'wss://example.org');
    final transport = client.transport();
    transport.close();
    await store.clear();
    expect(store.token, isEmpty);
    expect(store.myName, isEmpty);
    expect(store.alerts, isTrue);
    expect(store.proxy, 'localhost:8000');
  });

  test('push tokens persist across logout and register/unregister endpoints work',
      () async {
    SharedPreferences.setMockInitialValues({});
    final store = AuthStore();
    await store.init();
    await store.setPushToken(
        kind: 'apns', token: 'a' * 64, environment: 'sandbox');
    await store.setPushToken(
        kind: 'voip', token: 'b' * 64, environment: 'sandbox');
    await store.saveSession(
        token: 'tok', pid: 'u1', name: 'Alice', baseUrl: 'http://127.0.0.1:1');
    await store.clear();
    expect(store.apnsToken, 'a' * 64);
    expect(store.voipToken, 'b' * 64);
    expect(store.pushEnv, 'sandbox');

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final seen = <String>[];
    final sub = server.listen((req) async {
      final body = await utf8.decoder.bind(req).join();
      seen.add('${req.method} ${req.uri} $body');
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({'code': 0, 'data': null}));
      await req.response.close();
    });
    addTearDown(sub.cancel);

    await store.saveSession(
        token: 'tok2',
        pid: 'u2',
        name: 'Bob',
        baseUrl: 'http://127.0.0.1:${server.port}');
    final api = ApiClient(baseUrl: store.baseUrl, store: store);
    await api.registerPushDevice(
      tokenKind: 'voip',
      deviceToken: 'b' * 64,
      environment: 'sandbox',
    );
    await api.unregisterPushDevice(tokenKind: 'voip', deviceToken: 'b' * 64);
    expect(seen.first, startsWith('POST /api/chat/push/devices '));
    expect(seen.first, contains('"tokenKind":"voip"'));
    expect(seen.last,
        startsWith('DELETE /api/chat/push/devices?tokenKind=voip&deviceToken='));
  });

  test('UpdateInfo parses JSON, compares versions/builds, and checkUpdate calls public endpoint',
      () async {
    final info = UpdateInfo.fromJson({
      'platform': 'android',
      'latestVersion': '0.5.4',
      'latestBuild': 21,
      'force': true,
      'releaseNotes': '新版本说明',
      'downloadUrl': 'https://example.com/WenHeChat.apk',
      'mirrorUrl': 'https://mirror.example.com/WenHeChat.apk',
      'sha256': 'a' * 64,
      'sizeBytes': 1024,
    }, defaultHasUpdate: true);
    expect(info.hasUpdate, isTrue);
    expect(info.force, isTrue);
    expect(info.isNewerThan('0.3.2', 5), isTrue);
    expect(info.isNewerThan('0.5.0', 17), isTrue);
    expect(info.isNewerThan('0.5.4', 21), isFalse);
    expect(info.isNewerThan('0.3.2', 0), isTrue);
    expect(info.isNewerThan('0.6.0', 0), isFalse);

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final seen = <String>[];
    final sub = server.listen((req) async {
      seen.add('${req.method} ${req.uri}');
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({
        'code': 0,
        'data': {
          'hasUpdate': true,
          'platform': 'android',
          'latestVersion': '0.5.10',
          'latestBuild': 27,
          'force': false,
          'releaseNotes': '测试更新',
          'downloadUrl': 'https://example.com/app.apk',
          'mirrorUrl': '',
          'sha256': 'b' * 64,
          'sizeBytes': 2048,
          'publishedAt': '2026-12-28T04:00:00Z',
        }
      }));
      await req.response.close();
    });
    addTearDown(sub.cancel);

    SharedPreferences.setMockInitialValues({});
    final store = AuthStore();
    await store.init();
    final api = ApiClient(baseUrl: 'http://127.0.0.1:${server.port}', store: store);
    final result = await api.checkUpdate();
    expect(result.hasUpdate, isTrue);
    expect(result.latestVersion, '0.5.10');
    expect(result.sha256, 'b' * 64);
    expect(seen.single, startsWith('GET /api/chat/update?platform='));
    expect(seen.single, contains('currentVersion=0.5.9'));
    expect(seen.single, contains('build=26'));
  });

  test('detectImageType infers MIME type from magic bytes and sends proper Content-Type',
      () async {
    final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00]);
    final jpg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]);
    expect(ApiClient.detectImageType(png, '/tmp/raw').mediaType.mimeType, 'image/png');
    expect(ApiClient.detectImageType(png, '/tmp/raw').ext, 'png');
    expect(ApiClient.detectImageType(jpg, '/tmp/raw').mediaType.mimeType, 'image/jpeg');
    expect(ApiClient.detectImageType(jpg, '/tmp/raw').ext, 'jpg');

    final tmp = await File('${Directory.systemTemp.path}/avatar_test_${DateTime.now().microsecondsSinceEpoch}').writeAsBytes(png);
    addTearDown(() => tmp.deleteSync());

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    late String capturedBody;
    final sub = server.listen((req) async {
      capturedBody = await latin1.decoder.bind(req).join();
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({
        'code': 0,
        'data': {'avatarUrl': 'https://wenheblue.cn/oss-img/avatar/test.png'}
      }));
      await req.response.close();
    });
    addTearDown(sub.cancel);

    SharedPreferences.setMockInitialValues({});
    final store = AuthStore();
    await store.init();
    await store.saveSession(token: 'tok', pid: 'p1', name: 'Me', baseUrl: 'http://127.0.0.1:${server.port}');
    final api = ApiClient(baseUrl: store.baseUrl, store: store);
    final url = await api.uploadAvatar(tmp.path);
    expect(url, 'https://wenheblue.cn/oss-img/avatar/test.png');
    expect(capturedBody, contains('content-type: image/png'));
    expect(store.myAvatar, url);
  });

  test('auth register/sendCode/captcha endpoints hit expected routes and save session',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final seen = <String>[];
    final sub = server.listen((req) async {
      final body = await utf8.decoder.bind(req).join();
      seen.add('${req.method} ${req.uri.path} $body');
      req.response.headers.contentType = ContentType.json;
      if (req.uri.path == '/api/auth/captcha') {
        req.response.write(jsonEncode({'code': 0, 'data': {'token': 'cap1', 'targetX': 120}}));
      } else if (req.uri.path == '/api/auth/register') {
        req.response.write(jsonEncode({
          'code': 0,
          'data': {
            'token': 'reg-tok',
            'user': {'pid': 'u9', 'nickname': '新用户', 'avatarUrl': ''}
          }
        }));
      } else {
        req.response.write(jsonEncode({'code': 0, 'data': null}));
      }
      await req.response.close();
    });
    addTearDown(sub.cancel);

    SharedPreferences.setMockInitialValues({});
    final store = AuthStore();
    await store.init();
    final api = ApiClient(baseUrl: 'http://127.0.0.1:${server.port}', store: store);
    final cap = await api.fetchCaptcha();
    expect(cap.token, 'cap1');
    expect(cap.targetX, 120);
    await api.sendCode('13800138000');
    await api.register(
      account: '13800138000',
      password: 'password123',
      nickname: '新用户',
      code: '123456',
      captchaToken: cap.token,
      captchaX: cap.targetX,
    );
    expect(store.token, 'reg-tok');
    expect(store.myName, '新用户');
    expect(seen.length, 3);
    expect(seen[1], startsWith('POST /api/auth/send-code '));
    expect(seen[2], startsWith('POST /api/auth/register '));
  });

  test('HTTP client sends authenticated requests through the configured proxy',
      () async {
    final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => proxy.close(force: true));
    SharedPreferences.setMockInitialValues({});
    final store = AuthStore();
    await store.init();
    await store.setProxy('127.0.0.1:${proxy.port}');
    await store.saveSession(
        token: 'sample',
        pid: 'test',
        name: '本地测试',
        baseUrl: 'http://chat.invalid');
    final handled = proxy.first.then((request) async {
      expect(request.headers.host, 'chat.invalid');
      expect(request.uri.path, '/api/chat/access');
      expect(request.headers.value('Authorization'), 'sample');
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode({
        'code': 0,
        'data': {'enabled': true}
      }));
      await request.response.close();
    });
    final client = ApiClient(baseUrl: store.baseUrl, store: store);
    expect(await client.chatEnabled(), isTrue);
    await handled;
  });

  test('LocalMessageStore persists, searches multi-token full-text, and clears recalled items',
      () async {
    final tmpDir = await Directory.systemTemp.createTemp('wenhe_local_idx_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));

    final store = LocalMessageStore(accountKey: 'acct1', customDirPath: tmpDir.path);
    await store.init();
    final now = DateTime.now();
    final m1 = ChatMessage(
      id: 10,
      conversationId: 1,
      senderPid: 'u1',
      senderName: '林知夏',
      kind: 'text',
      content: '周三下午三点在三楼会议室评审架构方案',
      clientMsgId: 'c10',
      createdAt: now.subtract(const Duration(minutes: 5)),
    );
    final m2 = ChatMessage(
      id: 11,
      conversationId: 1,
      senderPid: 'u2',
      senderName: '小张',
      kind: 'text',
      content: '收到，我会带上设计稿',
      clientMsgId: 'c11',
      createdAt: now,
      replyToId: 10,
      replyTo: m1.toReplyPreview(),
    );
    store.upsert(1, [m1, m2]);
    await store.flushNow();

    final reloaded = LocalMessageStore(accountKey: 'acct1', customDirPath: tmpDir.path);
    await reloaded.init();
    expect(reloaded.totalMessageCount, 2);

    // 多关键词 AND 全文检索
    final hits = reloaded.search('会议室 架构');
    expect(hits.length, 1);
    expect(hits.single.message.id, 10);
    expect(hits.single.snippet, contains('架构方案'));

    // 撤回后从搜索索引中移除并同步更新引用预览
    reloaded.markRecalled(1, 10, now);
    expect(reloaded.search('会议室'), isEmpty);
    final updatedReply = reloaded.messagesFor(1).firstWhere((m) => m.id == 11);
    expect(updatedReply.replyTo?.recalled, isTrue);
    expect(updatedReply.replyTo?.displayText, '原消息已撤回');

    await reloaded.clearCurrent();
    expect(reloaded.totalMessageCount, 0);
  });

  test('QrScanPayload parses login QR, group QR, user ID, URL and plain text', () {
    final login1 = QrScanPayload.parse('wenhechat://login?token=abc123&device=Windows');
    expect(login1.kind, QrActionKind.login);
    expect(login1.loginToken, 'abc123');
    expect(login1.loginDevice, 'Windows');

    final login2 = QrScanPayload.parse('https://wenheblue.cn/chat/qr-login?code=tk999');
    expect(login2.kind, QrActionKind.login);
    expect(login2.loginToken, 'tk999');

    final grp = QrScanPayload.parse('wenhechat://group/42');
    expect(grp.kind, QrActionKind.group);
    expect(grp.groupId, 42);

    final usr1 = QrScanPayload.parse('wenhechat://user/pid_001');
    expect(usr1.kind, QrActionKind.user);
    expect(usr1.userKey, 'pid_001');

    final usr2 = QrScanPayload.parse('WH-A3979088');
    expect(usr2.kind, QrActionKind.user);
    expect(usr2.userKey, 'WH-A3979088');

    final web = QrScanPayload.parse('https://wenheblue.cn/posts/1');
    expect(web.kind, QrActionKind.url);

    final txt = QrScanPayload.parse('普通二维码内容');
    expect(txt.kind, QrActionKind.text);
  });

  // This optional fixture is deliberately restricted to the local integration server.
  const password = String.fromEnvironment('CHAT_FIXTURE_PASSWORD');
  test(
      'local Spring server: real Flutter network stack with web sockets and files',
      () async {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    final store = AuthStore();
    await store.init();
    final api = ApiClient(baseUrl: 'http://127.0.0.1:18428', store: store);
    await api.login('a@example.com', password);
    addTearDown(api.logout);
    expect(await api.chatEnabled(), isTrue);
    final peer = (await api.contacts('b@example.com')).single;
    final room = await api.createSingle(peer.pid);
    final socket = ChatSocket(api: api);
    addTearDown(socket.dispose);
    await socket.connect();
    expect(socket.isConnected, isTrue);
    final text = '来自 Flutter 的消息 ${DateTime.now().millisecondsSinceEpoch}';
    final incoming = socket.messages.firstWhere((msg) => msg.content == text);
    final sent = await api.sendText(room.id, text);
    expect((await incoming.timeout(const Duration(seconds: 5))).id, sent.id);
    final bytes = Uint8List.fromList([0, 7, 42, 255]);
    final file = await api.sendFile(room.id, '附件测试.bin', bytes);
    expect(file.content, '附件测试.bin');
    expect(await api.download(file.id), bytes);
    final latest = await api.messages(room.id, size: 2);
    expect(latest.messages.map((m) => m.id), [sent.id, file.id]);
    await api.markRead(room.id, file.id);
  }, skip: password.isEmpty);
}
