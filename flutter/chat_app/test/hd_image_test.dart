import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:chat_app/api.dart';
import 'package:chat_app/models.dart';
import 'package:chat_app/screens/image_preview_screen.dart';
import 'package:chat_app/store.dart';
import 'package:chat_app/utils/sha256.dart';
import 'package:chat_app/widgets/message_bubble.dart';

void main() {
  group('Pure-Dart SHA-256 FIPS 180-4 vectors', () {
    test('empty, abc, and multi-block message match standard vectors', () {
      expect(
        sha256Hex(Uint8List(0)),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      expect(
        sha256Hex(Uint8List.fromList(utf8.encode('abc'))),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(
        sha256Hex(Uint8List.fromList(
            utf8.encode('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'))),
        '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
      );
    });
  });

  group('ImageAssetSummary & ChatMessage JSON serialization', () {
    test('round-trips imageAsset and clears on recall', () {
      final raw = <String, dynamic>{
        'id': 42,
        'conversationId': 7,
        'senderPid': 'u1',
        'senderName': 'Alice',
        'kind': 'image',
        'content': '',
        'imageUrl': '/api/images/img-1/preview',
        'clientMsgId': 'c-1',
        'imageAsset': {
          'imageId': 'img-1',
          'status': 'READY',
          'mode': 'ORIGINAL',
          'width': 4000,
          'height': 3000,
          'originalAvailable': true,
          'thumbnailUrl': '/api/images/img-1/thumbnail',
          'thumbnailWidth': 360,
          'thumbnailHeight': 270,
          'previewUrl': '/api/images/img-1/preview',
          'previewWidth': 2048,
          'previewHeight': 1536,
          'previewSizeBytes': 480000,
          'originalUrl': '/api/images/img-1/original',
          'originalSizeBytes': 3355443,
          'originalSha256': 'a' * 64,
          'originalFilename': 'photo.jpg',
        },
      };

      final msg = ChatMessage.fromJson(raw);
      expect(msg.imageAsset, isNotNull);
      expect(msg.imageAsset!.originalAvailable, isTrue);
      expect(msg.imageAsset!.thumbnailWidth, 360);
      expect(msg.imageAsset!.previewWidth, 2048);
      expect(msg.imageAsset!.originalSizeBytes, 3355443);

      final roundTrip = ChatMessage.fromJson(msg.toJson());
      expect(roundTrip.imageAsset!.imageId, 'img-1');
      expect(roundTrip.imageAsset!.originalSha256, 'a' * 64);

      final recalled = msg.copyWith(recalled: true, clearImageUrl: true);
      expect(recalled.imageUrl, isNull);
      expect(recalled.imageAsset, isNull);
    });
  });

  group('HD Image UI AC-07 & AC-08 separation', () {
    const normalAsset = ImageAssetSummary(
      imageId: 'norm-1',
      status: 'READY',
      mode: 'NORMAL',
      width: 2000,
      height: 1500,
      originalAvailable: false,
      thumbnailUrl: '/api/images/norm-1/thumbnail',
      thumbnailWidth: 360,
      thumbnailHeight: 270,
      previewUrl: '/api/images/norm-1/preview',
      previewWidth: 2000,
      previewHeight: 1500,
    );

    const origAsset = ImageAssetSummary(
      imageId: 'orig-1',
      status: 'READY',
      mode: 'ORIGINAL',
      width: 4000,
      height: 3000,
      originalAvailable: true,
      thumbnailUrl: '/api/images/orig-1/thumbnail',
      thumbnailWidth: 360,
      thumbnailHeight: 270,
      previewUrl: '/api/images/orig-1/preview',
      previewWidth: 2048,
      previewHeight: 1536,
      originalUrl: '/api/images/orig-1/original',
      originalSizeBytes: 3355443, // 3.20 MB
      originalSha256: 'b12345',
      originalFilename: 'camera.jpg',
    );

    testWidgets('MessageBubble requests ONLY thumbnail URL and shows badge only for ORIGINAL',
        (tester) async {
      final msgNorm = ChatMessage(
        id: 1,
        conversationId: 1,
        senderPid: 'p1',
        senderName: 'Bob',
        kind: 'image',
        content: '',
        imageAsset: normalAsset,
        clientMsgId: 'm1',
      );
      final msgOrig = ChatMessage(
        id: 2,
        conversationId: 1,
        senderPid: 'p1',
        senderName: 'Bob',
        kind: 'image',
        content: '',
        imageAsset: origAsset,
        clientMsgId: 'm2',
      );

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              MessageBubble(
                message: msgNorm,
                mine: false,
                serverBaseUrl: 'https://wenheblue.cn',
                authHeaders: const {'Authorization': 'tok-1'},
              ),
              MessageBubble(
                message: msgOrig,
                mine: false,
                serverBaseUrl: 'https://wenheblue.cn',
                authHeaders: const {'Authorization': 'tok-1'},
              ),
            ],
          ),
        ),
      ));

      final images = tester.widgetList<Image>(find.byType(Image)).toList();
      final urls = images
          .map((i) => i.image)
          .whereType<NetworkImage>()
          .map((ni) => ni.url)
          .toList();
      expect(urls, contains('https://wenheblue.cn/api/images/norm-1/thumbnail'));
      expect(urls, contains('https://wenheblue.cn/api/images/orig-1/thumbnail'));
      expect(urls.any((u) => u.contains('/preview') || u.contains('/original')), isFalse);
      // 仅原图模式消息显示「原图」角标
      expect(find.text('原图'), findsOneWidget);
    });

    testWidgets('ImagePreviewScreen hides 查看原图 in NORMAL mode', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: ImagePreviewScreen(
          url: 'https://wenheblue.cn/api/images/norm-1/preview',
          heroTag: 'h-norm',
          imageAsset: normalAsset,
          serverBaseUrl: 'https://wenheblue.cn',
        ),
      ));

      expect(find.textContaining('查看原图'), findsNothing);
    });

    testWidgets('ImagePreviewScreen displays 查看原图 (3.20 MB) in ORIGINAL mode',
        (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: ImagePreviewScreen(
          url: 'https://wenheblue.cn/api/images/orig-1/preview',
          heroTag: 'h-orig',
          imageAsset: origAsset,
          serverBaseUrl: 'https://wenheblue.cn',
        ),
      ));

      expect(find.text('查看原图 (3.20 MB)'), findsOneWidget);
    });
  });

  group('WeChat upload progress ring & multipart progress', () {
    testWidgets('sending image shows WeChat circular ring without text clutter',
        (tester) async {
      final msg = ChatMessage(
        id: -1,
        conversationId: 1,
        senderPid: 'me',
        senderName: '我',
        kind: 'image',
        content: '',
        imageUrl: '/nonexistent/local.jpg',
        clientMsgId: 'up-img-1',
        state: MessageState.sending,
      );

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MessageBubble(
            message: msg,
            mine: true,
            uploadProgress: 0.45,
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byKey(const ValueKey('wx-image-ring')), findsOneWidget);
      expect(find.text('发送中'), findsNothing);
    });

    testWidgets('sending video shows WeChat ring with pause icon & clean duration',
        (tester) async {
      final msg = ChatMessage(
        id: -2,
        conversationId: 1,
        senderPid: 'me',
        senderName: '我',
        kind: 'video',
        content: '2',
        imageUrl: '/nonexistent/video.mp4',
        clientMsgId: 'up-vid-1',
        state: MessageState.sending,
      );

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MessageBubble(
            message: msg,
            mine: true,
            uploadProgress: 0.62,
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byKey(const ValueKey('wx-video-ring')), findsOneWidget);
      expect(find.text('0:02'), findsOneWidget);
      expect(find.text('上传视频…'), findsNothing);
      expect(find.text('发送中'), findsNothing);
    });

    test('uploadImageAsset emits monotonic real progress callbacks', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);
        int receivedBytes = 0;
        String? contentType;
        server.listen((req) async {
          contentType = req.headers.contentType?.toString();
          await for (final chunk in req) {
            receivedBytes += chunk.length;
          }
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'code': 0,
            'data': {'imageId': 'img-prog-1'},
          }));
          await req.response.close();
        });

        final tmpDir = await Directory.systemTemp.createTemp('wx_prog_');
        addTearDown(() => tmpDir.delete(recursive: true));
        final jpg = File('${tmpDir.path}/sample.jpg');
        // 256 KB valid-magic JPEG payload so chunked slicing emits multiple ticks
        final payload = Uint8List(256 * 1024);
        payload[0] = 0xFF;
        payload[1] = 0xD8;
        payload[2] = 0xFF;
        await jpg.writeAsBytes(payload);

        SharedPreferences.setMockInitialValues({'chat.token': 'tok-test'});
        final store = AuthStore();
        await store.init();
        final api = ApiClient(
          baseUrl: 'http://127.0.0.1:${server.port}',
          store: store,
        );

        final ticks = <double>[];
        final id = await api.uploadImageAsset(
          jpg.path,
          originalMode: true,
          clientRequestId: 'req-prog-1',
          onProgress: ticks.add,
        );

        expect(id, 'img-prog-1');
        expect(contentType, contains('multipart/form-data'));
        expect(receivedBytes, greaterThan(payload.length));
        expect(ticks.length, greaterThanOrEqualTo(2));
        expect(ticks.first, greaterThan(0.0));
        expect(ticks.last, 1.0);
        for (var i = 1; i < ticks.length; i++) {
          expect(ticks[i], greaterThanOrEqualTo(ticks[i - 1]));
        }
      }, _RealLoopbackHttpOverrides());
    });
  });
}

class _RealLoopbackHttpOverrides extends HttpOverrides {}
