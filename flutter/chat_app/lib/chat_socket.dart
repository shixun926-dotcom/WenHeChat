import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:web_socket_channel/io.dart';

import 'package:web_socket_channel/web_socket_channel.dart';

import 'api.dart';
import 'config.dart';
import 'models.dart';

/// 聊天 WebSocket 连接：票据换连接、心跳应答、指数退避重连。
class ChatSocket {
  final ApiClient api;

  WebSocketChannel? _channel;
  StreamSubscription? _subscription;
  Timer? _retryTimer;
  Timer? _pongWatchdog;
  int _attempt = 0;
  bool _disposed = false;
  bool _connecting = false;
  String _lastStatus = 'connecting';

  final StreamController<ChatMessage> _messages =
      StreamController<ChatMessage>.broadcast();
  final StreamController<RecallEvent> _recalls =
      StreamController<RecallEvent>.broadcast();
  final StreamController<ReadReceiptEvent> _readReceipts =
      StreamController<ReadReceiptEvent>.broadcast();
  final StreamController<void> _directoryUpdates =
      StreamController<void>.broadcast();
  final StreamController<ConversationUpdatedEvent> _conversationUpdates =
      StreamController<ConversationUpdatedEvent>.broadcast();
  final StreamController<String> _status = StreamController<String>.broadcast();
  final StreamController<int> _openConversations =
      StreamController<int>.broadcast();
  final StreamController<UpdateInfo> _updates =
      StreamController<UpdateInfo>.broadcast();
  final StreamController<int> _updateProgress =
      StreamController<int>.broadcast();
  final StreamController<Map<String, dynamic>> _updateState =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<Map<String, dynamic>> _voicePlayback =
      StreamController<Map<String, dynamic>>.broadcast();
  final List<String> _pendingCallActions = [];
  final Map<String, Map<String, dynamic>> _incomingCalls = {};
  String? _pendingAutoAcceptCallId;

  static const device = MethodChannel('wenhe/chat');
  String? _callId;
  HttpClient? _transport;

  ChatSocket({required this.api}) {
    if (Platform.isAndroid || Platform.isIOS) {
      device.setMethodCallHandler((call) async {
        if (_disposed) return;
        if (call.method == 'updateState' && call.arguments is Map) {
          final map = Map<String, dynamic>.from(call.arguments as Map);
          if (!_updateState.isClosed) _updateState.add(map);
          final pct = map['progress'];
          if (pct is num && !_updateProgress.isClosed) {
            _updateProgress.add(pct.toInt());
          }
          return;
        }
        if (call.method == 'updateProgress') {
          final pct = call.arguments is num ? (call.arguments as num).toInt() : 0;
          if (!_updateProgress.isClosed) _updateProgress.add(pct);
          return;
        }
        if (call.method == 'voicePlayback' && call.arguments is Map) {
          final map = Map<String, dynamic>.from(call.arguments as Map);
          if (!_voicePlayback.isClosed) _voicePlayback.add(map);
          return;
        }
        if (call.method == 'signal') {
          final frame = jsonDecode(call.arguments as String);
          if (frame['callId'] != _callId) return;
          if (frame['type'] == 'closed') {
            _callId = null;
          } else if (frame['type'] == 'call') {
            _channel?.sink.add(call.arguments);
          }
          return;
        }
        if (call.method == 'registerPush' && call.arguments is Map) {
          final args = Map<String, dynamic>.from(call.arguments as Map);
          final kind = (args['tokenKind'] ?? '').toString();
          final token = (args['deviceToken'] ?? '').toString();
          final env = (args['environment'] ?? 'production').toString();
          if (kind.isEmpty || token.isEmpty) return;
          await api.store.setPushToken(
            kind: kind,
            token: token,
            environment: env,
          );
          if (api.store.token.isEmpty) return;
          if (kind == 'apns' && !api.store.alerts) return;
          try {
            await api.registerPushDevice(
              tokenKind: kind,
              deviceToken: token,
              environment: env,
            );
          } catch (_) {
            // 网络暂时不可用时留待下次进入会话页重试同步。
          }
          return;
        }
        if (call.method == 'openConversation') {
          final rawId = call.arguments;
          final id = rawId is num ? rawId.toInt() : int.tryParse('$rawId');
          if (id != null && id > 0 && !_openConversations.isClosed) {
            _openConversations.add(id);
          }
          return;
        }
        if (call.method == 'callAction' && call.arguments is Map) {
          final args = Map<String, dynamic>.from(call.arguments as Map);
          final id = (args['callId'] ?? '').toString();
          final action = (args['action'] ?? '').toString();
          if (id.isEmpty || action.isEmpty) return;
          if (action == 'accept' || action == 'end' || action == 'sync') {
            if (action == 'accept') {
              _callId = id;
              if (Platform.isIOS) {
                final info = _incomingCalls.remove(id);
                if (info != null) {
                  unawaited(_openIosIncomingMedia(id, info));
                } else {
                  _pendingAutoAcceptCallId = id;
                }
                return;
              }
            }
            if (action == 'end') {
              _incomingCalls.remove(id);
              if (_pendingAutoAcceptCallId == id) _pendingAutoAcceptCallId = null;
              if (_callId == id) _callId = null;
            }
            final payload = jsonEncode({
              'type': 'call',
              'action': action,
              'callId': id,
            });
            if (isConnected && _channel != null) {
              _channel!.sink.add(payload);
            } else {
              _pendingCallActions.add(payload);
              unawaited(ensureConnected());
            }
          }
        }
      });
    }
  }

  /// 将本地缓存的 iOS APNs / VoIP 令牌同步至当前登录账号，并拉取冷启动期间原生暂存的事件。
  Future<void> syncCachedPushTokens({bool includeApns = true}) async {
    if (!Platform.isIOS || api.store.token.isEmpty) return;
    try {
      await device.invokeMethod('syncNativeState');
    } catch (_) {}
    final env = api.store.pushEnv;
    final voip = api.store.voipToken;
    if (voip.isNotEmpty) {
      try {
        await api.registerPushDevice(
          tokenKind: 'voip',
          deviceToken: voip,
          environment: env,
        );
      } catch (_) {}
    }
    final apns = api.store.apnsToken;
    if (includeApns && api.store.alerts && apns.isNotEmpty) {
      try {
        await api.registerPushDevice(
          tokenKind: 'apns',
          deviceToken: apns,
          environment: env,
        );
      } catch (_) {}
    }
  }

  Future<void> _openIosIncomingMedia(String id, Map<String, dynamic> info) async {
    try {
      final servers = await api.iceServers();
      if (_disposed || _callId != id) return;
      await device.invokeMethod(
        'startCallMedia',
        jsonEncode({
          'type': 'start',
          'callId': id,
          'conversationId': info['conversationId'] ?? 0,
          'name': info['name'] ?? '',
          'video': info['video'] == true,
          'incoming': true,
          'autoAccept': true,
          'iceServers': servers,
        }),
      );
    } catch (_) {
      if (_callId == id) {
        _callId = null;
        _channel?.sink
            .add(jsonEncode({'type': 'call', 'action': 'end', 'callId': id}));
        device.invokeMethod('endCall', {'callId': id, 'reason': '媒体启动失败'});
      }
    }
  }

  Future<void> startCall(int conversationId, String name, bool video,
      {String? incoming}) async {
    if (Platform.isIOS) {
      if (_callId != null || !isConnected) {
        throw ApiException('请等待当前通话结束或网络恢复');
      }
      final id = incoming ?? ApiClient.newClientMsgId();
      _callId = id;
      try {
        final servers = await api.iceServers();
        if (_disposed || _callId != id) return;
        await device.invokeMethod('startOutgoingCall', {
          'callId': id,
          'name': name,
          'video': video,
        });
        await device.invokeMethod(
          'startCallMedia',
          jsonEncode({
            'type': 'start',
            'callId': id,
            'conversationId': conversationId,
            'name': name,
            'video': video,
            'incoming': false,
            'iceServers': servers,
          }),
        );
      } catch (_) {
        if (_callId == id) _callId = null;
        device.invokeMethod('endCall', {'callId': id, 'reason': '无法启动通话'});
        throw ApiException('无法拉起系统通话界面（CallKit）');
      }
      return;
    }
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

  void _endCall({String reason = '通话已结束'}) {
    final id = _callId;
    if (id == null) return;
    _callId = null;
    if (Platform.isIOS) {
      device.invokeMethod('endCall', {'callId': id, 'reason': reason});
    } else if (Platform.isAndroid) {
      device.invokeMethod('closeCall');
    }
  }

  Future<void> _signal(Map<String, dynamic> frame) async {
    final id = frame['callId']?.toString() ?? '';
    if (id.isEmpty) return;
    if (frame['action'] == 'invite') {
      try {
        final name = (frame['name'] ?? '').toString();
        final conversationId = (frame['conversationId'] as num).toInt();
        final video = frame['video'] == true;
        if (Platform.isIOS) {
          final info = {
            'conversationId': conversationId,
            'name': name,
            'video': video,
          };
          _callId = id;
          if (_pendingAutoAcceptCallId == id) {
            _pendingAutoAcceptCallId = null;
            await _openIosIncomingMedia(id, info);
          } else {
            _incomingCalls[id] = info;
            await device.invokeMethod('reportIncomingCall', {
              'callId': id,
              'conversationId': conversationId,
              'name': name,
              'video': video,
            });
          }
          return;
        }
        if (api.store.alerts && Platform.isAndroid) {
          await device.invokeMethod('notify', '$name 邀请你通话');
        }
        await startCall(conversationId, name, video, incoming: id);
      } catch (_) {
        _channel?.sink
            .add(jsonEncode({'type': 'call', 'action': 'end', 'callId': id}));
      }
    } else if (Platform.isIOS) {
      if (frame['action'] == 'end') {
        _incomingCalls.remove(id);
        if (_pendingAutoAcceptCallId == id) _pendingAutoAcceptCallId = null;
        if (_callId == id) _callId = null;
        await device.invokeMethod('endCall', {
          'callId': id,
          'reason': (frame['reason'] ?? '对方已挂断').toString(),
        });
      } else if (id == _callId) {
        await device.invokeMethod('signal', jsonEncode(frame));
      }
    } else if (id == _callId) {
      await device.invokeMethod('signal', jsonEncode(frame));
      if (frame['action'] == 'end' && _callId == id) _callId = null;
    }
  }

  Stream<ChatMessage> get messages => _messages.stream;
  Stream<RecallEvent> get recalls => _recalls.stream;
  Stream<ReadReceiptEvent> get readReceipts => _readReceipts.stream;
  Stream<void> get directoryUpdates => _directoryUpdates.stream;
  Stream<ConversationUpdatedEvent> get conversationUpdates =>
      _conversationUpdates.stream;
  Stream<String> get status => _status.stream;
  Stream<int> get openConversations => _openConversations.stream;
  Stream<UpdateInfo> get updates => _updates.stream;
  Stream<int> get updateProgress => _updateProgress.stream;
  Stream<Map<String, dynamic>> get updateState => _updateState.stream;
  Stream<Map<String, dynamic>> get voicePlayback => _voicePlayback.stream;
  String get lastStatus => _lastStatus;
  bool get isConnected => _lastStatus == 'connected';

  void _emitStatus(String value) {
    if (_lastStatus == value) return;
    _lastStatus = value;
    if (!_status.isClosed) _status.add(value);
  }

  Future<void> connect() async {
    if (_disposed || _connecting) return;
    _pongWatchdog?.cancel();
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
        unawaited(device.invokeMethod('wsAlive').catchError((_) {}));
      }
      if (Platform.isAndroid || Platform.isIOS) {
        channel.sink.add(jsonEncode({
          'type': 'call',
          'action': 'ready',
          'platform': Platform.isIOS ? 'ios' : 'android',
        }));
      }
      if (_pendingCallActions.isNotEmpty) {
        for (final pending in List<String>.from(_pendingCallActions)) {
          channel.sink.add(pending);
        }
        _pendingCallActions.clear();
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

  /// App 回到前台或手动触发重连时调用：已连接则主动发一次 ping 探活，3 秒无 pong 立即重连。
  Future<void> ensureConnected() async {
    if (_disposed || _connecting) return;
    if (_lastStatus == 'connected' && _channel != null) {
      try {
        _channel!.sink.add(jsonEncode({
          'type': 'ping',
          'ts': DateTime.now().millisecondsSinceEpoch,
        }));
        _pongWatchdog?.cancel();
        _pongWatchdog = Timer(const Duration(seconds: 3), () {
          if (_disposed || _connecting) return;
          _attempt = 0;
          _retryTimer?.cancel();
          unawaited(connect());
        });
        return;
      } catch (_) {
        // 发送探测帧失败说明底层连接已断开，直接进入重连。
      }
    }
    _attempt = 0;
    _retryTimer?.cancel();
    await connect();
  }

  void _onData(dynamic raw) {
    _pongWatchdog?.cancel();
    Map<String, dynamic> frame;
    try {
      frame = jsonDecode(raw as String) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final type = frame['type'] as String? ?? '';
    if (type == 'pong' || type == 'connected') {
      return;
    }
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
      if (Platform.isAndroid) {
        unawaited(device.invokeMethod('wsAlive').catchError((_) {}));
      }
      return;
    }
    if (type == 'update') {
      final release = frame['release'];
      final target = Platform.isIOS ? 'ios' : 'android';
      if (release is Map<String, dynamic> && release['platform'] == target) {
        final info = UpdateInfo.fromJson(release, defaultHasUpdate: true);
        if (info.isNewerThan(AppConfig.version, AppConfig.buildNumber) &&
            !_updates.isClosed) {
          _updates.add(info);
        }
      }
      return;
    }
    if (type == 'recall') {
      if (!_recalls.isClosed) {
        _recalls.add(RecallEvent.fromJson(frame));
      }
      return;
    }
    if (type == 'read') {
      if (!_readReceipts.isClosed) {
        _readReceipts.add(ReadReceiptEvent.fromJson(frame));
      }
      return;
    }
    if (type == 'directory_updated') {
      if (!_directoryUpdates.isClosed) {
        _directoryUpdates.add(null);
      }
      return;
    }
    if (type == 'conversation_updated') {
      if (!_conversationUpdates.isClosed) {
        _conversationUpdates.add(ConversationUpdatedEvent.fromJson(frame));
      }
      return;
    }
    if (type == 'message') {
      if (Platform.isAndroid) {
        unawaited(device.invokeMethod('wsAlive').catchError((_) {}));
      }
      final payload = frame['message'];
      if (payload is Map<String, dynamic> && !_messages.isClosed) {
        _messages.add(ChatMessage.fromJson(payload));
      }
    }
  }

  void _onError(Object error) {
    if (_disposed) return;
    _pongWatchdog?.cancel();
    _emitStatus('reconnecting');
    _scheduleRetry();
  }

  void _onDone() {
    if (_disposed) return;
    _pongWatchdog?.cancel();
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
    if (Platform.isAndroid || Platform.isIOS) {
      device.setMethodCallHandler(null);
    }
    _retryTimer?.cancel();
    _pongWatchdog?.cancel();
    _subscription?.cancel();
    _channel?.sink.close();
    _messages.close();
    _recalls.close();
    _readReceipts.close();
    _directoryUpdates.close();
    _conversationUpdates.close();
    _status.close();
    _openConversations.close();
    _updates.close();
    _updateProgress.close();
    _updateState.close();
    _voicePlayback.close();
  }
}
