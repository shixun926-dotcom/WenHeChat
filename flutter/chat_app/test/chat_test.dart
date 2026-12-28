import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

import 'package:chat_app/api.dart';
import 'package:chat_app/chat_socket.dart';
import 'package:chat_app/store.dart';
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
