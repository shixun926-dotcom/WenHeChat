import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:web_socket_channel/io.dart';

import 'package:web_socket_channel/web_socket_channel.dart';

import 'api.dart';
import 'models.dart';

/// 聊天 WebSocket 连接：票据换连接、心跳应答、指数退避重连。
class ChatSocket {
  final ApiClient api;

  WebSocketChannel? _channel;
  StreamSubscription? _subscription;
  Timer? _retryTimer;
  int _attempt = 0;
  bool _disposed = false;
  bool _connecting = false;
  String _lastStatus = 'connecting';

  final StreamController<ChatMessage> _messages =
      StreamController<ChatMessage>.broadcast();
  final StreamController<String> _status = StreamController<String>.broadcast();

  static const device = MethodChannel('wenhe/chat');
  String? _callId;
  HttpClient? _transport;

  ChatSocket({required this.api}) {
    if (Platform.isAndroid) {
      device.setMethodCallHandler((call) async {
        if (_disposed || call.method != 'signal') return;
        final frame = jsonDecode(call.arguments as String);
        if (frame['callId'] != _callId) return;
        if (frame['type'] == 'closed') {
          _callId = null;
        } else if (frame['type'] == 'call') {
          _channel?.sink.add(call.arguments);
        }
      });
    }
  }

  Future<void> startCall(int conversationId, String name, bool video,
      {String? incoming}) async {
    if (!Platform.isAndroid) throw ApiException('当前平台暂未开放通话');
    if (_callId != null || !isConnected) throw ApiException('请等待当前通话结束或网络恢复');
    final id = incoming ?? ApiClient.newClientMsgId();
    _callId = id;
    try {
      final servers = await api.iceServers();
      if (_disposed || _callId != id) return;
      await device.invokeMethod(
          'startCall',
          jsonEncode({
            'type': 'start',
            'callId': id,
            'conversationId': conversationId,
            'name': name,
            'video': video,
            'incoming': incoming != null,
            'iceServers': servers
          }));
    } catch (_) {
      if (_callId == id) _callId = null;
      throw ApiException('无法启动通话，请检查网络、服务端版本和系统 WebView');
    }
  }

  void _endCall() {
    if (_callId == null) return;
    _callId = null;
    device.invokeMethod('closeCall');
  }

  Future<void> _signal(Map<String, dynamic> frame) async {
    final id = frame['callId']?.toString() ?? '';
    if (id.isEmpty) return;
    if (frame['action'] == 'invite') {
      try {
        final name = (frame['name'] ?? '').toString();
        final conversationId = (frame['conversationId'] as num).toInt();
        final video = frame['video'] == true;
        if (api.store.alerts && Platform.isAndroid) {
          await device.invokeMethod('notify', '$name 邀请你通话');
        }
        await startCall(conversationId, name, video, incoming: id);
      } catch (_) {
        _channel?.sink
            .add(jsonEncode({'type': 'call', 'action': 'end', 'callId': id}));
      }
    } else if (id == _callId) {
      await device.invokeMethod('signal', jsonEncode(frame));
      if (frame['action'] == 'end' && _callId == id) _callId = null;
    }
  }

  Stream<ChatMessage> get messages => _messages.stream;
  Stream<String> get status => _status.stream;
  String get lastStatus => _lastStatus;
  bool get isConnected => _lastStatus == 'connected';

  void _emitStatus(String value) {
    if (_lastStatus == value) return;
    _lastStatus = value;
    if (!_status.isClosed) _status.add(value);
  }

  Future<void> connect() async {
    if (_disposed || _connecting) return;
    _endCall();
    _emitStatus('connecting');
    _connecting = true;
    _retryTimer?.cancel();
    WebSocketChannel? channel;
    try {
      await _subscription?.cancel();
      _subscription = null;
      await _channel?.sink.close();
      _channel = null;

      final ticket = await api.issueTicket();
      if (ticket.isEmpty) throw ApiException('未取得 WebSocket 票据');
      final uri = Uri.parse('${api.wsBaseUrl}/ws/chat?ticket=$ticket');
      if (_disposed) return;
      _transport?.close(force: true);
      _transport = api.transport();
      channel = IOWebSocketChannel.connect(uri,
          customClient: _transport,
          connectTimeout: const Duration(seconds: 12),
          pingInterval: const Duration(seconds: 25));
      _channel = channel;
      await channel.ready.timeout(const Duration(seconds: 12));
      if (_disposed || _channel != channel) {
        await channel.sink.close();
        return;
      }
      _attempt = 0;
      _emitStatus('connected');
      if (Platform.isAndroid) {
        channel.sink.add(jsonEncode({'type': 'call', 'action': 'ready'}));
      }
      _subscription = channel.stream.listen(
        _onData,
        onError: _onError,
        onDone: _onDone,
        cancelOnError: true,
      );
    } catch (err) {
      if (_channel == channel) _channel = null;
      if (err is ApiException &&
          (err.message.contains('登录已失效') || err.message.contains('未开通'))) {
        _emitStatus('revoked');
        return;
      }
      _emitStatus('reconnecting');
      _scheduleRetry();
    } finally {
      _connecting = false;
    }
  }

  /// App 回到前台或手动触发重连时调用；已连接则不做任何事。
  Future<void> ensureConnected() async {
    if (_disposed || _connecting || _lastStatus == 'connected') return;
    _attempt = 0;
    _retryTimer?.cancel();
    await connect();
  }

  void _onData(dynamic raw) {
    Map<String, dynamic> frame;
    try {
      frame = jsonDecode(raw as String) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final type = frame['type'] as String? ?? '';
    if (type == 'call') {
      _signal(frame);
      return;
    }
    if (type == 'revoked') {
      _emitStatus('revoked');
      _endCall();
      return;
    }
    if (type == 'ping') {
      _channel?.sink.add(jsonEncode({'type': 'pong', 'ts': frame['ts']}));
      return;
    }
    if (type == 'message') {
      final payload = frame['message'];
      if (payload is Map<String, dynamic> && !_messages.isClosed) {
        _messages.add(ChatMessage.fromJson(payload));
      }
    }
  }

  void _onError(Object error) {
    if (_disposed) return;
    _emitStatus('reconnecting');
    _scheduleRetry();
  }

  void _onDone() {
    if (_disposed) return;
    _emitStatus('reconnecting');
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (_disposed) return;
    _endCall();
    _attempt += 1;
    // 前几次快速重试，之后退避到 15 秒，避免弱网下频繁请求票据。
    final delays = [1, 2, 4, 8, 15];
    final seconds = delays[min(_attempt - 1, delays.length - 1)];
    _retryTimer?.cancel();
    _retryTimer = Timer(Duration(seconds: seconds), connect);
  }

  void dispose() {
    _disposed = true;
    _endCall();
    _transport?.close(force: true);
    if (Platform.isAndroid) device.setMethodCallHandler(null);
    _retryTimer?.cancel();
    _subscription?.cancel();
    _channel?.sink.close();
    _messages.close();
    _status.close();
  }
}
