import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../api.dart';
import '../chat_socket.dart';
import '../local_message_store.dart';
import '../models.dart';
import '../store.dart';
import '../theme.dart';
import '../utils/format.dart';
import '../utils/ui.dart';
import '../widgets/app_avatar.dart';
import '../widgets/emoji_sticker_panel.dart';
import '../widgets/empty_state.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/message_bubble.dart';
import 'friend_profile_screen.dart';
import 'group_settings_screen.dart';
import 'image_preview_screen.dart';
import 'image_send_editor_screen.dart';
import 'profile_edit_screen.dart';

class ChatScreen extends StatefulWidget {
  final ApiClient api;
  final ChatSocket socket;
  final AuthStore store;
  final Conversation conversation;
  final LocalMessageStore? localStore;
  final int? initialHighlightMessageId;

  const ChatScreen({
    super.key,
    required this.api,
    required this.socket,
    required this.store,
    required this.conversation,
    this.localStore,
    this.initialHighlightMessageId,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  final _scroll = ScrollController();
  final _searchCtrl = TextEditingController();
  final Map<int, GlobalKey> _msgKeys = {};
  StreamSubscription<ChatMessage>? _messageSub;
  StreamSubscription<RecallEvent>? _recallSub;
  StreamSubscription<ReadReceiptEvent>? _readSub;
  StreamSubscription<ConversationUpdatedEvent>? _convSub;
  StreamSubscription<String>? _statusSub;
  StreamSubscription<Map<String, dynamic>>? _voicePlaySub;
  Timer? _highlightTimer;
  Timer? _voiceTimer;

  late Conversation _conv;
  List<ChatMessage> _messages = [];
  final Map<String, int> _readCursors = {};
  ChatMessage? _replyTarget;
  int? _highlightedId;
  bool _searching = false;
  bool _showEmoji = false;
  bool _showPlusTray = false;
  bool _voiceMode = false;
  bool _recordingVoice = false;
  bool _cancelVoiceDrag = false;
  int _voiceRecordSec = 0;
  double _voiceAmplitude = 0.0;
  DateTime? _voiceStartTime;
  double _voicePointerStartY = 0;
  String? _playingVoiceId;
  String _dismissedAnnKey = '';
  List<LocalSearchHit> _searchHits = [];
  int _searchIndex = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = false;
  bool _uploading = false;
  bool _atBottom = true;
  double? _listHeight;
  int _pendingNew = 0;
  int _tempId = 0;
  int _lastRead = 0;
  String _status = 'connecting';
  bool _handledInitialJump = false;

  int get _convId => _conv.id;
  String get _myPid => widget.store.myPid;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _conv = widget.conversation;
    _status = widget.socket.lastStatus;
    for (final m in _conv.members) {
      if (m.lastReadMessageId > 0) {
        _readCursors[m.pid] = m.lastReadMessageId;
      }
    }
    _inputFocus.addListener(() {
      if (_inputFocus.hasFocus && (_showEmoji || _showPlusTray) && mounted) {
        setState(() {
          _showEmoji = false;
          _showPlusTray = false;
        });
      }
    });
    _voicePlaySub = widget.socket.voicePlayback.listen((evt) {
      if (!mounted) return;
      final id = (evt['id'] ?? '').toString();
      final playing = evt['playing'] == true;
      final err = (evt['error'] ?? '').toString().trim();
      setState(() {
        if (playing) {
          _playingVoiceId = id;
        } else if (_playingVoiceId == id || id.isEmpty) {
          _playingVoiceId = null;
        }
      });
      if (err.isNotEmpty) showAppSnack(context, err);
    });
    _messageSub = widget.socket.messages
        .where((message) => message.conversationId == _convId)
        .listen(_onIncoming);
    _recallSub = widget.socket.recalls
        .where((e) => e.conversationId == _convId)
        .listen(_onRecallEvent);
    _readSub = widget.socket.readReceipts
        .where((e) => e.conversationId == _convId)
        .listen(_onReadReceipt);
    _convSub = widget.socket.conversationUpdates
        .where((e) => e.conversationId == _convId)
        .listen((_) => unawaited(_refreshConversationMeta()));
    _statusSub = widget.socket.status.listen((value) {
      if (!mounted) return;
      setState(() => _status = value);
      if (value == 'connected' && !_loading) _load();
    });
    _searchCtrl.addListener(_runInChatSearch);
    _scroll.addListener(_onScroll);
    _load();
  }

  Future<void> _refreshConversationMeta() async {
    try {
      final fresh = await widget.api.conversationDetail(_convId);
      if (!mounted) return;
      setState(() => _conv = fresh);
    } on ApiException catch (e) {
      if (mounted && (e.message.contains('不在') || e.message.contains('不存在'))) {
        Navigator.of(context).maybePop();
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _highlightTimer?.cancel();
    _voiceTimer?.cancel();
    if (_recordingVoice) {
      unawaited(ChatSocket.device
          .invokeMethod('stopVoiceRecord', {'cancel': true})
          .catchError((_) {}));
    }
    if (_playingVoiceId != null) {
      unawaited(ChatSocket.device.invokeMethod('stopVoicePlay').catchError((_) {}));
    }
    _voicePlaySub?.cancel();
    _messageSub?.cancel();
    _recallSub?.cancel();
    _readSub?.cancel();
    _convSub?.cancel();
    _statusSub?.cancel();
    _scroll.removeListener(_onScroll);
    _searchCtrl.removeListener(_runInChatSearch);
    _searchCtrl.dispose();
    _inputFocus.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      widget.socket.ensureConnected();
      if (!_loading) _load();
    }
  }

  Future<void> _load() async {
    try {
      final page = await widget.api.messages(_convId);
      if (!mounted) return;
      widget.localStore?.upsert(_convId, page.messages);
      setState(() {
        for (final entry in page.readCursors.entries) {
          final prev = _readCursors[entry.key] ?? 0;
          if (entry.value > prev) _readCursors[entry.key] = entry.value;
        }
        final previous = _messages.where((m) => m.id > 0).toList();
        final overlapping =
            previous.isNotEmpty && page.messages.any((m) => _indexOf(m) >= 0);
        final byId = {
          if (overlapping || _loading)
            for (final item in previous) item.id: item,
          for (final item in page.messages) item.id: item,
          if (page.messages.isNotEmpty)
            for (final item in previous)
              if (item.id > page.messages.last.id) item.id: item,
        };
        final clients = byId.values.map((m) => m.clientMsgId).toSet();
        _messages = [
          ...(byId.values.toList()..sort((a, b) => a.id.compareTo(b.id))),
          ..._messages
              .where((m) => m.id < 0 && !clients.contains(m.clientMsgId))
        ];
        if (!overlapping || _loading || !page.hasMore) _hasMore = page.hasMore;
        _loading = false;
      });
      if (_searching) _runInChatSearch();
      final jumpId = !_handledInitialJump ? widget.initialHighlightMessageId : null;
      if (jumpId != null && jumpId > 0) {
        _handledInitialJump = true;
        unawaited(_jumpToMessage(jumpId));
      } else if (_atBottom) {
        _scrollToBottom(animate: false);
      }
      if (page.messages.isNotEmpty) _markRead(page.messages.last.id);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      showAppSnack(context, e.message);
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore) return;
    int? anchorId;
    for (final message in _messages) {
      if (message.id > 0) {
        anchorId = message.id;
        break;
      }
    }
    if (anchorId == null) return;

    final oldMax = _scroll.hasClients ? _scroll.position.maxScrollExtent : 0.0;
    final oldPixels = _scroll.hasClients ? _scroll.position.pixels : 0.0;
    setState(() => _loadingMore = true);
    try {
      final page = await widget.api.messages(_convId, beforeId: anchorId);
      if (!mounted) return;
      widget.localStore?.upsert(_convId, page.messages);
      final existingIds = _messages.map((m) => m.id).toSet();
      final older =
          page.messages.where((m) => !existingIds.contains(m.id)).toList();
      setState(() {
        _messages = [...older, ..._messages];
        _hasMore = page.hasMore;
        _loadingMore = false;
      });
      if (_searching) _runInChatSearch();
      // 插入历史消息后补偿滚动偏移，避免视口跳回顶部
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        final delta = _scroll.position.maxScrollExtent - oldMax;
        final target = (oldPixels + delta)
            .clamp(0.0, _scroll.position.maxScrollExtent)
            .toDouble();
        _scroll.jumpTo(target);
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
      showAppSnack(context, e.message);
    }
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    final atBottom = pos.maxScrollExtent - pos.pixels <= 80;
    if (atBottom != _atBottom || (atBottom && _pendingNew > 0)) {
      setState(() {
        _atBottom = atBottom;
        if (atBottom) _pendingNew = 0;
      });
    }
    if (atBottom &&
        _messages.isNotEmpty &&
        _messages.last.id > 0 &&
        _lastRead != _messages.last.id) {
      _markRead(_messages.last.id);
    }
    if (pos.pixels <= 60) _loadMore();
  }

  int _indexOf(ChatMessage message) {
    if (message.clientMsgId.isNotEmpty) {
      final byClient =
          _messages.indexWhere((e) => e.clientMsgId == message.clientMsgId);
      if (byClient >= 0) return byClient;
    }
    if (message.id > 0) {
      return _messages.indexWhere((e) => e.id == message.id);
    }
    return -1;
  }

  void _onIncoming(ChatMessage message) {
    widget.localStore?.upsert(_convId, [message]);
    final index = _indexOf(message);
    if (index >= 0) {
      setState(() => _messages[index] = message);
      if (message.senderPid != _myPid && message.id > 0) {
        _markRead(message.id);
      }
      return;
    }
    final wasAtBottom = _atBottom;
    setState(() {
      _messages = [..._messages, message];
      if (!wasAtBottom && message.senderPid != _myPid) _pendingNew += 1;
    });
    if (_searching) _runInChatSearch();
    if (wasAtBottom) _scrollToBottom();
    if (message.senderPid != _myPid && message.id > 0) {
      _markRead(message.id);
    }
  }

  void _onRecallEvent(RecallEvent event) {
    widget.localStore?.markRecalled(_convId, event.messageId, event.recalledAt);
    _applyRecallLocal(event.messageId, event.recalledAt);
  }

  void _applyRecallLocal(int messageId, DateTime? recalledAt) {
    if (!mounted) return;
    setState(() {
      if (_replyTarget?.id == messageId) _replyTarget = null;
      _messages = _messages.map((m) {
        if (m.id == messageId) {
          return m.copyWith(
            content: '',
            clearImageUrl: true,
            recalled: true,
            recalledAt: recalledAt ?? DateTime.now(),
          );
        }
        if (m.replyTo != null && m.replyTo!.id == messageId && !m.replyTo!.recalled) {
          return m.copyWith(
            replyTo: m.replyTo!.copyWith(content: '', recalled: true),
          );
        }
        return m;
      }).toList();
    });
    if (_searching) _runInChatSearch();
  }

  void _onReadReceipt(ReadReceiptEvent event) {
    if (!mounted) return;
    final prev = _readCursors[event.readerPid] ?? 0;
    if (event.lastReadMessageId > prev) {
      setState(() => _readCursors[event.readerPid] = event.lastReadMessageId);
    }
  }

  void _runInChatSearch() {
    if (!mounted) return;
    final q = _searchCtrl.text.trim();
    if (q.isEmpty) {
      setState(() {
        _searchHits = [];
        _searchIndex = 0;
      });
      return;
    }
    final hits = widget.localStore != null
        ? widget.localStore!.search(q, conversationId: _convId, limit: 100)
        : _searchLoadedOnly(q);
    setState(() {
      _searchHits = hits;
      _searchIndex = 0;
    });
    if (hits.isNotEmpty) {
      unawaited(_jumpToMessage(hits.first.message.id));
    }
  }

  List<LocalSearchHit> _searchLoadedOnly(String rawQuery) {
    final tokens = rawQuery
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return const [];
    final out = <LocalSearchHit>[];
    for (final m in _messages.reversed) {
      if (m.id <= 0 || m.recalled) continue;
      final hay = '${m.content.toLowerCase()} ${m.senderName.toLowerCase()}';
      if (tokens.every(hay.contains)) {
        out.add(LocalSearchHit(
          conversationId: _convId,
          message: m,
          snippet: LocalMessageStore.buildSnippet(m.content, tokens.first),
          tokens: tokens,
        ));
      }
    }
    return out;
  }

  Future<void> _jumpToMessage(int targetId) async {
    // 若目标消息尚未加载到当前列表，自动尝试向上翻页最多 6 次拉取
    var guard = 0;
    while (mounted &&
        !_messages.any((m) => m.id == targetId) &&
        _hasMore &&
        guard < 6) {
      guard++;
      await _loadMore();
    }
    if (!mounted) return;
    final msgIdx = _messages.indexWhere((m) => m.id == targetId);
    if (msgIdx < 0) {
      showAppSnack(context, '原消息较早，可向上加载更多记录查看');
      return;
    }
    _highlightTimer?.cancel();
    setState(() => _highlightedId = targetId);
    _highlightTimer = Timer(const Duration(milliseconds: 2200), () {
      if (mounted && _highlightedId == targetId) {
        setState(() => _highlightedId = null);
      }
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final key = _msgKeys[targetId];
      final ctx = key?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.42,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        );
      } else if (_scroll.hasClients && _messages.isNotEmpty) {
        final ratio = (msgIdx / _messages.length).clamp(0.0, 1.0);
        final est = _scroll.position.maxScrollExtent * ratio;
        _scroll.jumpTo(est.clamp(0.0, _scroll.position.maxScrollExtent));
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final retryCtx = _msgKeys[targetId]?.currentContext;
          if (mounted && retryCtx != null) {
            Scrollable.ensureVisible(
              retryCtx,
              alignment: 0.42,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
            );
          }
        });
      }
    });
  }

  Future<void> _showMessageActions(ChatMessage msg) async {
    if (msg.recalled || msg.kind == 'system' || msg.state != MessageState.sent || msg.id <= 0) return;
    final canCopy = msg.kind == 'text' && msg.content.isNotEmpty;
    final canSaveSticker = (msg.kind == 'image' || msg.kind == 'sticker') &&
        (msg.imageUrl?.startsWith('http') ?? false);
    final canRecall = msg.canRecallNow(myPid: _myPid);

    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => AppSheet(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _actionItem(ctx, Icons.reply_rounded, '回复', 'reply'),
              if (canSaveSticker) ...[
                const Divider(height: 0.5, thickness: 0.5),
                _actionItem(ctx, Icons.favorite_border_rounded, '添加到表情', 'sticker'),
              ],
              if (canCopy) ...[
                const Divider(height: 0.5, thickness: 0.5),
                _actionItem(ctx, Icons.copy_rounded, '复制内容', 'copy'),
              ],
              if (canRecall) ...[
                const Divider(height: 0.5, thickness: 0.5),
                _actionItem(ctx, Icons.undo_rounded, '撤回消息', 'recall',
                    destructive: true),
              ],
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'reply') {
      setState(() => _replyTarget = msg);
      _inputFocus.requestFocus();
    } else if (action == 'sticker') {
      try {
        await widget.api.saveStickerFromUrl(msg.imageUrl!);
        if (mounted) showAppSnack(context, '已添加到自定义表情包');
      } on ApiException catch (e) {
        if (mounted) showAppSnack(context, e.message);
      }
    } else if (action == 'copy') {
      await Clipboard.setData(ClipboardData(text: msg.content));
      if (mounted) showAppSnack(context, '已复制消息内容');
    } else if (action == 'recall') {
      await _recall(msg);
    }
  }

  Widget _actionItem(
      BuildContext ctx, IconData icon, String label, String value,
      {bool destructive = false}) {
    final color = destructive ? AppColors.critText : AppColors.ink;
    return InkWell(
      onTap: () => Navigator.of(ctx).pop(value),
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        child: Row(
          children: [
            Icon(icon, size: 20, color: color),
            const SizedBox(width: 12),
            Text(
              label,
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _recall(ChatMessage msg) async {
    try {
      final updated = await widget.api.recallMessage(msg.id);
      widget.localStore?.markRecalled(_convId, msg.id, updated.recalledAt);
      _applyRecallLocal(msg.id, updated.recalledAt);
      if (mounted) showAppSnack(context, '已撤回消息');
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    }
  }

  ({String? label, bool done, bool tappable}) _receiptFor(ChatMessage msg) {
    if (msg.senderPid != _myPid ||
        msg.kind == 'system' ||
        msg.state != MessageState.sent ||
        msg.recalled ||
        msg.id <= 0) {
      return (label: null, done: false, tappable: false);
    }
    final others = _conv.members
        .where((m) => m.pid != _myPid)
        .toList();
    if (others.isEmpty) {
      return (label: null, done: false, tappable: false);
    }
    var readCount = 0;
    for (final m in others) {
      final cursor = _readCursors[m.pid] ?? m.lastReadMessageId;
      if (cursor >= msg.id) readCount++;
    }
    if (_conv.type == 'single') {
      return readCount > 0
          ? (label: '已读', done: true, tappable: false)
          : (label: '未读', done: false, tappable: false);
    }
    if (readCount <= 0) {
      return (label: '未读', done: false, tappable: true);
    }
    if (readCount >= others.length) {
      return (label: '全部已读', done: true, tappable: true);
    }
    return (label: '$readCount 人已读', done: true, tappable: true);
  }

  Future<void> _showReadReceiptSheet(ChatMessage msg) async {
    final others = _conv.members
        .where((m) => m.pid != _myPid)
        .toList();
    final readMembers = <Member>[];
    final unreadMembers = <Member>[];
    for (final m in others) {
      final cursor = _readCursors[m.pid] ?? m.lastReadMessageId;
      if (cursor >= msg.id) {
        readMembers.add(m);
      } else {
        unreadMembers.add(m);
      }
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => AppSheet(
        heightFactor: 0.58,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 6, 20, 20),
          children: [
            const Text(
              '消息已读详情',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16.5,
                fontWeight: FontWeight.w700,
                color: AppColors.ink,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              '已读（${readMembers.length}）',
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: AppColors.accentText,
              ),
            ),
            const SizedBox(height: 6),
            if (readMembers.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text('暂无人已读',
                    style: TextStyle(fontSize: 13, color: AppColors.slate500)),
              )
            else
              for (final m in readMembers) _receiptMemberRow(m),
            const SizedBox(height: 14),
            Text(
              '未读（${unreadMembers.length}）',
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: AppColors.slate500,
              ),
            ),
            const SizedBox(height: 6),
            if (unreadMembers.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text('全部成员均已读',
                    style: TextStyle(fontSize: 13, color: AppColors.okText)),
              )
            else
              for (final m in unreadMembers) _receiptMemberRow(m),
          ],
        ),
      ),
    );
  }

  Widget _receiptMemberRow(Member m) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          AppAvatar(name: m.name, imageUrl: m.avatarUrl, size: 34),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              m.name.isEmpty ? '未命名成员' : m.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w500,
                color: AppColors.ink,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _markRead(int messageId) async {
    if (messageId <= _lastRead ||
        !_atBottom ||
        !mounted ||
        ModalRoute.of(context)?.isCurrent != true ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    final old = _lastRead;
    _lastRead = messageId;
    try {
      await widget.api.markRead(_convId, messageId);
    } catch (_) {
      if (_lastRead == messageId) _lastRead = old;
      // 已读回执失败不影响聊天主流程
    }
  }

  void _scrollToBottom({bool animate = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final target = _scroll.position.maxScrollExtent;
      if (animate) {
        _scroll.animateTo(
          target,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      } else {
        _scroll.jumpTo(target);
      }
    });
  }

  void _appendOptimistic(ChatMessage message) {
    setState(() => _messages = [..._messages, message]);
    _scrollToBottom();
  }

  void _resolveOptimistic(ChatMessage message) {
    widget.localStore?.upsert(_convId, [message]);
    final index = _indexOf(message);
    if (!mounted) return;
    if (index >= 0) {
      setState(() => _messages[index] = message);
    } else {
      setState(() => _messages = [..._messages, message]);
      _scrollToBottom();
    }
  }

  void _failOptimistic(String clientMsgId) {
    if (!mounted) return;
    final index = _messages.indexWhere((m) => m.clientMsgId == clientMsgId);
    if (index < 0) return;
    setState(() {
      _messages[index] = _messages[index].copyWith(state: MessageState.failed);
    });
  }

  Future<void> _sendText() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    final reply = _replyTarget;
    _input.clear();
    if (reply != null) setState(() => _replyTarget = null);
    final clientMsgId = ApiClient.newClientMsgId();
    _appendOptimistic(ChatMessage(
      id: --_tempId,
      conversationId: _convId,
      senderPid: _myPid,
      senderName: widget.store.myName,
      kind: 'text',
      content: text,
      clientMsgId: clientMsgId,
      createdAt: DateTime.now(),
      state: MessageState.sending,
      replyToId: reply?.id,
      replyTo: reply?.toReplyPreview(),
    ));
    try {
      final sent = await widget.api.sendText(
        _convId,
        text,
        clientMsgId: clientMsgId,
        replyToId: reply?.id,
      );
      _resolveOptimistic(sent);
    } on ApiException catch (e) {
      _failOptimistic(clientMsgId);
      if (mounted) showAppSnack(context, e.message);
    }
  }

  Future<void> _sendSticker(StickerItem sticker) async {
    if (sticker.imageUrl.isEmpty) return;
    final reply = _replyTarget;
    if (reply != null) setState(() => _replyTarget = null);
    final clientMsgId = ApiClient.newClientMsgId();
    _appendOptimistic(ChatMessage(
      id: --_tempId,
      conversationId: _convId,
      senderPid: _myPid,
      senderName: widget.store.myName,
      kind: 'sticker',
      content: '',
      imageUrl: sticker.imageUrl,
      clientMsgId: clientMsgId,
      createdAt: DateTime.now(),
      state: MessageState.sending,
      replyToId: reply?.id,
      replyTo: reply?.toReplyPreview(),
    ));
    try {
      final sent = await widget.api.sendSticker(
        _convId,
        sticker.imageUrl,
        clientMsgId: clientMsgId,
        replyToId: reply?.id,
      );
      _resolveOptimistic(sent);
    } on ApiException catch (e) {
      _failOptimistic(clientMsgId);
      if (mounted) showAppSnack(context, e.message);
    }
  }

  void _insertEmoji(String emoji) {
    final sel = _input.selection;
    final text = _input.text;
    final start = sel.isValid && sel.start >= 0 ? sel.start : text.length;
    final end = sel.isValid && sel.end >= 0 ? sel.end : text.length;
    final next = text.replaceRange(start, end, emoji);
    _input.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: start + emoji.length),
    );
  }

  Future<void> _openGroupSettings() async {
    final res = await Navigator.of(context).push<GroupSettingsResult>(
      MaterialPageRoute(
        builder: (_) => GroupSettingsScreen(
          api: widget.api,
          socket: widget.socket,
          store: widget.store,
          initialConversation: _conv,
          localStore: widget.localStore,
        ),
      ),
    );
    if (!mounted || res == null) return;
    if (res.left) {
      Navigator.of(context).maybePop();
      return;
    }
    setState(() {
      if (res.conversation != null) _conv = res.conversation!;
      if (res.cleared) {
        _messages = [];
        _hasMore = false;
      }
      if (res.openSearch) _searching = true;
    });
  }

  Future<void> _call(bool video) async {
    try {
      await widget.socket.startCall(_convId, _conv.displayName, video);
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    }
  }

  static bool _isEditableTextFile(String name, Uint8List bytes) {
    if (bytes.length > 256 * 1024) return false;
    final lower = name.toLowerCase();
    const exts = [
      '.txt', '.md', '.json', '.csv', '.xml', '.yml', '.yaml', '.ini', '.log',
      '.env', '.html', '.css', '.js', '.ts', '.dart', '.java', '.kt', '.py',
      '.sql', '.sh', '.conf', '.properties',
    ];
    if (!exts.any(lower.endsWith)) return false;
    try {
      utf8.decode(bytes);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<({String name, Uint8List bytes})?> _confirmAndEditFileSheet(
    String initialName,
    Uint8List initialBytes,
  ) async {
    final nameCtrl = TextEditingController(text: initialName);
    final canEditText = _isEditableTextFile(initialName, initialBytes);
    final contentCtrl = TextEditingController(
      text: canEditText ? utf8.decode(initialBytes, allowMalformed: true) : '',
    );
    var editingBody = false;
    try {
      final res = await showModalBottomSheet<({String name, Uint8List bytes})>(
        context: context,
        isScrollControlled: true,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setSheet) => Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
            child: AppSheet(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            color: AppColors.accentSoft,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(Icons.insert_drive_file_outlined,
                              color: AppColors.accentFill, size: 22),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                '发送文件',
                                style: TextStyle(
                                  fontSize: 16.5,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.ink,
                                ),
                              ),
                              Text(
                                '大小 ${_fmtBytes(initialBytes.length)} · 发送前可重命名${canEditText ? "或编辑内容" : ""}',
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppColors.slate500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: nameCtrl,
                      maxLength: 180,
                      decoration: const InputDecoration(
                        labelText: '文件名（可编辑）',
                        hintText: '输入发送的文件名',
                        counterText: '',
                      ),
                    ),
                    if (canEditText) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          TextButton.icon(
                            onPressed: () =>
                                setSheet(() => editingBody = !editingBody),
                            icon: Icon(
                              editingBody
                                  ? Icons.expand_less_rounded
                                  : Icons.edit_note_rounded,
                              size: 19,
                            ),
                            label: Text(editingBody ? '收起文本编辑' : '编辑文件内容'),
                          ),
                        ],
                      ),
                      if (editingBody) ...[
                        const SizedBox(height: 4),
                        TextField(
                          controller: contentCtrl,
                          minLines: 5,
                          maxLines: 10,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontFamily: 'monospace',
                            height: 1.45,
                          ),
                          decoration: const InputDecoration(
                            hintText: '在此直接编辑文本文件内容…',
                            alignLabelWithHint: true,
                          ),
                        ),
                      ],
                    ],
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => Navigator.of(ctx).pop(null),
                            child: const Text('取消'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF07C160),
                            ),
                            onPressed: () {
                              final clean = nameCtrl.text.trim();
                              if (clean.isEmpty ||
                                  clean == '.' ||
                                  clean == '..' ||
                                  RegExp(r'[<>:"/\\|?*]').hasMatch(clean)) {
                                showAppSnack(ctx, '请输入合法的文件名');
                                return;
                              }
                              final outBytes = canEditText && editingBody
                                  ? Uint8List.fromList(utf8.encode(contentCtrl.text))
                                  : initialBytes;
                              if (outBytes.isEmpty) {
                                showAppSnack(ctx, '文件内容不能为空');
                                return;
                              }
                              Navigator.of(ctx)
                                  .pop((name: clean, bytes: outBytes));
                            },
                            child: const Text('发送文件'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      return res;
    } finally {
      nameCtrl.dispose();
      contentCtrl.dispose();
    }
  }

  Future<void> _file([ChatMessage? message]) async {
    if (_uploading) return;
    setState(() => _uploading = true);
    try {
      if (message == null) {
        final file =
            await ChatSocket.device.invokeMapMethod<String, dynamic>('pick');
        if (file == null || !mounted) return;
        final rawName = (file['name'] ?? 'attachment.bin').toString();
        final rawBytes = file['bytes'] as Uint8List;
        setState(() => _uploading = false);
        final edited = await _confirmAndEditFileSheet(rawName, rawBytes);
        if (edited == null || !mounted) return;
        setState(() => _uploading = true);
        final replyId = _replyTarget?.id;
        if (replyId != null) setState(() => _replyTarget = null);
        final sent = await widget.api.sendFile(
          _convId,
          edited.name,
          edited.bytes,
          replyToId: replyId,
        );
        _resolveOptimistic(sent);
      } else {
        final bytes = await widget.api.download(message.id);
        if (!mounted) return;
        final saved = await ChatSocket.device.invokeMethod<bool>(
            'save', {'name': message.content, 'bytes': bytes});
        if (saved == true && mounted) showAppSnack(context, '文件已保存');
      }
    } on PlatformException catch (e) {
      if (mounted) showAppSnack(context, e.message ?? '文件操作失败');
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    } catch (_) {
      if (mounted) showAppSnack(context, '文件传输失败，请检查网络');
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  static bool _isStaticHdImagePath(String path) {
    final lower = path.toLowerCase();
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png');
  }

  static String _fmtBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  final Map<String, ({String path, bool original, String reqId})> _pendingHdUploads = {};
  final Map<String, double> _uploadProgress = {};
  final Map<String, ({String? thumbPath, double? aspectRatio})> _localVideoMeta = {};

  void _setUploadProgress(String clientMsgId, double value) {
    if (!mounted) return;
    final clamped = value.clamp(0.04, 1.0);
    final prev = _uploadProgress[clientMsgId] ?? -1.0;
    if ((clamped - prev).abs() < 0.015 && clamped < 0.99) return;
    setState(() => _uploadProgress[clientMsgId] = clamped);
  }

  void _clearUploadProgress(String clientMsgId) {
    if (_uploadProgress.remove(clientMsgId) != null && mounted) {
      setState(() {});
    }
  }

  Future<void> _sendImage({ImageSource source = ImageSource.gallery}) async {
    if (_uploading) return;
    XFile? picked;
    try {
      picked = await ImagePicker().pickImage(source: source);
    } catch (_) {
      if (mounted) {
        showAppSnack(
          context,
          source == ImageSource.camera ? '无法打开相机，请检查相机权限' : '无法打开相册，请检查系统权限',
        );
      }
      return;
    }
    if (picked == null || !mounted) return;
    await _sendImageFile(picked.path);
  }

  Future<void> _sendImageFile(
    String pickedPath, {
    bool? presetOriginal,
  }) async {
    if (_uploading || !mounted) return;
    var activePath = pickedPath;
    var fileSize = await File(activePath).length();
    if (fileSize <= 0) {
      if (mounted) showAppSnack(context, '图片文件为空');
      return;
    }
    if (fileSize > 20 * 1024 * 1024) {
      if (mounted) showAppSnack(context, '图片不能超过 20 MB');
      return;
    }

    var isHdStatic = _isStaticHdImagePath(activePath);
    bool originalMode = presetOriginal ?? false;
    if (presetOriginal == null) {
      final result = await Navigator.of(context).push<ImageSendResult>(
        MaterialPageRoute(
          builder: (_) => ImageSendEditorScreen(
            filePath: activePath,
            initialFileSize: fileSize,
            allowOriginal: isHdStatic,
          ),
        ),
      );
      if (result == null || !mounted) return;
      activePath = result.filePath;
      originalMode = result.sendOriginal;
      fileSize = await File(activePath).length();
      isHdStatic = _isStaticHdImagePath(activePath);
    }

    final reply = _replyTarget;
    if (reply != null) setState(() => _replyTarget = null);
    final clientMsgId = ApiClient.newClientMsgId();
    final clientReqId = ApiClient.newClientMsgId();

    _uploadProgress[clientMsgId] = 0.05;
    _appendOptimistic(ChatMessage(
      id: --_tempId,
      conversationId: _convId,
      senderPid: _myPid,
      senderName: widget.store.myName,
      senderAvatar: widget.store.myAvatar,
      kind: 'image',
      content: '',
      imageUrl: activePath,
      clientMsgId: clientMsgId,
      createdAt: DateTime.now(),
      state: MessageState.sending,
      replyToId: reply?.id,
      replyTo: reply?.toReplyPreview(),
    ));
    setState(() => _uploading = true);
    try {
      if (isHdStatic) {
        _pendingHdUploads[clientMsgId] =
            (path: activePath, original: originalMode, reqId: clientReqId);
        // 严禁在原图模式下做任何客户端压缩或重编码，直接上传原始文件流
        final imageId = await widget.api.uploadImageAsset(
          activePath,
          originalMode: originalMode,
          clientRequestId: clientReqId,
          onProgress: (p) => _setUploadProgress(clientMsgId, 0.05 + p * 0.78),
        );
        _setUploadProgress(clientMsgId, 0.88);
        await widget.api.waitForImageAssetReady(imageId);
        _setUploadProgress(clientMsgId, 0.96);
        final sent = await widget.api.sendImageAsset(
          _convId,
          imageId,
          clientMsgId: clientMsgId,
          replyToId: reply?.id,
        );
        _pendingHdUploads.remove(clientMsgId);
        _uploadProgress.remove(clientMsgId);
        _resolveOptimistic(sent);
      } else {
        var uploadPath = activePath;
        try {
          if (fileSize > 10 * 1024 * 1024 && Platform.isAndroid) {
            final shrunk = await ChatSocket.device.invokeMethod<String>(
              'compressLargeImage',
              {'path': uploadPath, 'maxDim': 3200, 'quality': 92},
            );
            if (shrunk != null && shrunk.isNotEmpty) uploadPath = shrunk;
          }
        } catch (_) {}
        final url = await widget.api.uploadImage(
          uploadPath,
          onProgress: (p) => _setUploadProgress(clientMsgId, 0.05 + p * 0.87),
        );
        if (url.isEmpty) throw ApiException('图片上传失败');
        _setUploadProgress(clientMsgId, 0.96);
        final sent = await widget.api.sendImage(
          _convId,
          url,
          clientMsgId: clientMsgId,
          replyToId: reply?.id,
        );
        _uploadProgress.remove(clientMsgId);
        _resolveOptimistic(sent);
      }
    } on ApiException catch (e) {
      _clearUploadProgress(clientMsgId);
      _failOptimistic(clientMsgId);
      if (mounted) showAppSnack(context, e.message);
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  /// 微信风格一体化拍摄入口：Android 直接打开「轻触拍照、长按 15 秒摄像」原生相机页。
  Future<void> _showShootSheet() async {
    if (_uploading) return;
    _inputFocus.unfocus();
    if (_showEmoji || _showPlusTray) {
      setState(() {
        _showEmoji = false;
        _showPlusTray = false;
      });
    }
    if (Platform.isAndroid) {
      try {
        final captured = await ChatSocket.device
            .invokeMapMethod<String, dynamic>('captureMedia');
        if (!mounted || captured == null) return;
        final kind = (captured['kind'] as String? ?? '').trim();
        final path = (captured['path'] as String? ?? '').trim();
        if (path.isEmpty) return;
        if (kind == 'photo') {
          await _sendImageFile(path, presetOriginal: captured['original'] == true);
        } else if (kind == 'video') {
          await _sendVideoFile(
            path,
            initialDurationSec: (captured['durationSec'] as num?)?.toInt() ?? 0,
          );
        }
        return;
      } on MissingPluginException {
        // 测试或无原生通道环境回退到底部菜单
      } on PlatformException catch (e) {
        if (mounted) showAppSnack(context, e.message ?? '无法打开相机');
        return;
      }
    }
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => AppSheet(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _actionItem(ctx, Icons.photo_camera_rounded, '拍摄照片', 'photo'),
              const Divider(height: 0.5, thickness: 0.5),
              _actionItem(ctx, Icons.videocam_rounded, '拍摄视频（15 秒内）', 'video'),
            ],
          ),
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'photo') {
      await _sendImage(source: ImageSource.camera);
    } else if (choice == 'video') {
      await _shootVideo();
    }
  }

  Future<void> _shootVideo() async {
    if (_uploading) return;
    XFile? picked;
    try {
      picked = await ImagePicker().pickVideo(
        source: ImageSource.camera,
        maxDuration: const Duration(seconds: 15),
      );
    } catch (_) {
      if (mounted) showAppSnack(context, '无法打开相机录像，请检查相机和麦克风权限');
      return;
    }
    if (picked == null || !mounted) return;
    await _sendVideoFile(picked.path);
  }

  Future<void> _sendVideoFile(String videoPath, {int initialDurationSec = 0}) async {
    if (_uploading || !mounted) return;
    var durationSec = initialDurationSec;
    var sizeBytes = 0;
    String? thumbPath;
    double? aspectRatio;
    try {
      sizeBytes = await File(videoPath).length();
      if (Platform.isAndroid) {
        final info = await ChatSocket.device
            .invokeMapMethod<String, dynamic>('inspectVideo', {'path': videoPath});
        if (info != null) {
          final durMs = (info['durationMs'] as num?)?.toInt() ?? 0;
          final detected = (info['durationSec'] as num?)?.toInt() ?? 0;
          if (detected > 0) durationSec = detected;
          final tp = (info['thumbPath'] as String?)?.trim();
          if (tp != null && tp.isNotEmpty) thumbPath = tp;
          final vw = (info['width'] as num?)?.toDouble() ?? 0;
          final vh = (info['height'] as num?)?.toDouble() ?? 0;
          if (vw > 0 && vh > 0) aspectRatio = vw / vh;
          if (durMs > 16200) {
            if (mounted) showAppSnack(context, '视频超过 15 秒，请重新拍摄 15 秒以内的短视频');
            return;
          }
        }
      }
    } catch (_) {}
    if (sizeBytes <= 0 || sizeBytes > 25 * 1024 * 1024) {
      if (mounted) showAppSnack(context, '视频文件过大（上限 25 MB），请缩短录制时长');
      return;
    }

    final reply = _replyTarget;
    if (reply != null) setState(() => _replyTarget = null);
    final clientMsgId = ApiClient.newClientMsgId();
    _uploadProgress[clientMsgId] = 0.05;
    if (thumbPath != null || aspectRatio != null) {
      _localVideoMeta[clientMsgId] =
          (thumbPath: thumbPath, aspectRatio: aspectRatio);
    }
    _appendOptimistic(ChatMessage(
      id: --_tempId,
      conversationId: _convId,
      senderPid: _myPid,
      senderName: widget.store.myName,
      senderAvatar: widget.store.myAvatar,
      kind: 'video',
      content: durationSec > 0 ? '$durationSec' : '',
      imageUrl: videoPath,
      clientMsgId: clientMsgId,
      createdAt: DateTime.now(),
      state: MessageState.sending,
      replyToId: reply?.id,
      replyTo: reply?.toReplyPreview(),
    ));
    setState(() => _uploading = true);
    try {
      final url = await widget.api.uploadVideo(
        videoPath,
        onProgress: (p) => _setUploadProgress(clientMsgId, 0.05 + p * 0.89),
      );
      if (url.isEmpty) throw ApiException('视频上传失败');
      _setUploadProgress(clientMsgId, 0.96);
      final sent = await widget.api.sendVideo(
        _convId,
        url,
        durationSec: durationSec > 0 ? durationSec : null,
        clientMsgId: clientMsgId,
        replyToId: reply?.id,
      );
      _uploadProgress.remove(clientMsgId);
      _resolveOptimistic(sent);
    } on ApiException catch (e) {
      _clearUploadProgress(clientMsgId);
      _failOptimistic(clientMsgId);
      if (mounted) showAppSnack(context, e.message);
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  void _openImageGallery(ChatMessage tapped) {
    final galleryMsgs = _messages.where((m) {
      if (m.recalled || m.state != MessageState.sent) return false;
      if (m.kind != 'image' && m.kind != 'sticker') return false;
      if (m.imageAsset != null) return true;
      return (m.imageUrl ?? '').trim().startsWith('http');
    }).toList();
    if (galleryMsgs.isEmpty) return;

    final items = galleryMsgs.map((m) {
      final tag = 'chat-image-${m.clientMsgId.isNotEmpty ? m.clientMsgId : m.id}';
      final asset = m.imageAsset;
      if (asset != null) {
        return ImagePreviewItem(
          url: widget.api.resolveUrl(asset.previewUrl ?? '/api/images/${asset.imageId}/preview'),
          heroTag: tag,
          imageAsset: asset,
          thumbnailUrl: widget.api.resolveUrl(asset.thumbnailUrl ?? '/api/images/${asset.imageId}/thumbnail'),
        );
      }
      return ImagePreviewItem(
        url: (m.imageUrl ?? '').trim(),
        heroTag: tag,
      );
    }).toList();

    var idx = galleryMsgs.indexWhere((m) =>
        (tapped.id > 0 && m.id == tapped.id) ||
        (tapped.clientMsgId.isNotEmpty && m.clientMsgId == tapped.clientMsgId));
    if (idx < 0) idx = 0;

    final initial = items[idx];
    Navigator.of(context).push(
      PageRouteBuilder(
        pageBuilder: (_, __, ___) => ImagePreviewScreen(
          url: initial.url,
          heroTag: initial.heroTag,
          imageAsset: initial.imageAsset,
          thumbnailUrl: initial.thumbnailUrl,
          items: items,
          initialIndex: idx,
          authHeaders: widget.api.authHeaders,
          api: widget.api,
          serverBaseUrl: widget.api.baseUrl,
        ),
        transitionsBuilder: (_, animation, __, child) =>
            FadeTransition(opacity: animation, child: child),
        transitionDuration: const Duration(milliseconds: 180),
        reverseTransitionDuration: const Duration(milliseconds: 140),
      ),
    );
  }

  Future<void> _playVideo(ChatMessage msg) async {
    final url = (msg.imageUrl ?? '').trim();
    if (url.isEmpty) return;
    if (!Platform.isAndroid) {
      showAppSnack(context, '当前平台暂不支持内嵌视频播放');
      return;
    }
    try {
      await ChatSocket.device.invokeMethod('playVideo', {
        'url': url,
        'title': '${msg.senderName.isEmpty ? "视频" : msg.senderName} · 短视频',
      });
    } on PlatformException catch (e) {
      if (mounted) showAppSnack(context, e.message ?? '无法播放视频');
    }
  }

  String _voiceKeyOf(ChatMessage msg) =>
      msg.id > 0 ? 'm_${msg.id}' : 'c_${msg.clientMsgId}';

  Future<void> _playVoice(ChatMessage msg) async {
    final url = (msg.imageUrl ?? '').trim();
    if (url.isEmpty) return;
    if (!Platform.isAndroid) {
      showAppSnack(context, '当前平台暂不支持内嵌语音播放');
      return;
    }
    final key = _voiceKeyOf(msg);
    try {
      await ChatSocket.device.invokeMethod('playVoice', {
        'url': url,
        'id': key,
      });
    } on PlatformException catch (e) {
      if (mounted) showAppSnack(context, e.message ?? '无法播放语音');
    }
  }

  Future<void> _startVoiceRecording(double startY) async {
    if (_uploading || _recordingVoice) return;
    if (!Platform.isAndroid) {
      showAppSnack(context, '当前平台暂不支持按住录音');
      return;
    }
    hapticLight();
    _voicePointerStartY = startY;
    try {
      final res = await ChatSocket.device
          .invokeMapMethod<String, dynamic>('startVoiceRecord');
      if (!mounted || res == null) return;
      if (res['needsPermission'] == true) {
        showAppSnack(context, '请允许麦克风权限后再次按住说话');
        return;
      }
      if (res['started'] != true) return;
      setState(() {
        _recordingVoice = true;
        _cancelVoiceDrag = false;
        _voiceRecordSec = 0;
        _voiceAmplitude = 0.15;
        _voiceStartTime = DateTime.now();
      });
      _voiceTimer?.cancel();
      _voiceTimer = Timer.periodic(const Duration(milliseconds: 140), (_) async {
        if (!mounted || !_recordingVoice) return;
        final elapsed = _voiceStartTime == null
            ? 0
            : DateTime.now().difference(_voiceStartTime!).inSeconds;
        double amp = _voiceAmplitude;
        try {
          final v = await ChatSocket.device.invokeMethod<double>('voiceAmplitude');
          if (v != null) amp = v;
        } catch (_) {}
        if (!mounted || !_recordingVoice) return;
        setState(() {
          _voiceRecordSec = elapsed.clamp(0, 60);
          _voiceAmplitude = amp;
        });
        if (elapsed >= 60) {
          unawaited(_finishVoiceRecording(cancel: false));
        }
      });
    } on PlatformException catch (e) {
      if (mounted) showAppSnack(context, e.message ?? '无法启动录音');
    }
  }

  Future<void> _finishVoiceRecording({required bool cancel}) async {
    if (!_recordingVoice) return;
    _voiceTimer?.cancel();
    _voiceTimer = null;
    final shouldCancel = cancel || _cancelVoiceDrag;
    setState(() {
      _recordingVoice = false;
      _cancelVoiceDrag = false;
      _voiceRecordSec = 0;
      _voiceAmplitude = 0.0;
    });
    try {
      final res = await ChatSocket.device
          .invokeMapMethod<String, dynamic>('stopVoiceRecord', {'cancel': shouldCancel});
      if (!mounted || res == null) return;
      if (res['cancelled'] == true) {
        if (res['tooShort'] == true) showAppSnack(context, '说话时间太短');
        return;
      }
      final path = (res['path'] as String? ?? '').trim();
      final durationSec = (res['durationSec'] as num?)?.toInt() ?? 1;
      if (path.isNotEmpty) {
        await _sendVoiceFile(path, durationSec.clamp(1, 60));
      }
    } on PlatformException catch (e) {
      if (mounted) showAppSnack(context, e.message ?? '录音失败');
    }
  }

  Future<void> _sendVoiceFile(String voicePath, int durationSec) async {
    if (_uploading || !mounted) return;
    final reply = _replyTarget;
    if (reply != null) setState(() => _replyTarget = null);
    final clientMsgId = ApiClient.newClientMsgId();
    _appendOptimistic(ChatMessage(
      id: --_tempId,
      conversationId: _convId,
      senderPid: _myPid,
      senderName: widget.store.myName,
      senderAvatar: widget.store.myAvatar,
      kind: 'voice',
      content: '$durationSec',
      imageUrl: voicePath,
      clientMsgId: clientMsgId,
      createdAt: DateTime.now(),
      state: MessageState.sending,
      replyToId: reply?.id,
      replyTo: reply?.toReplyPreview(),
    ));
    setState(() => _uploading = true);
    try {
      final url = await widget.api.uploadVoice(voicePath);
      if (url.isEmpty) throw ApiException('语音上传失败');
      final sent = await widget.api.sendVoice(
        _convId,
        url,
        durationSec: durationSec,
        clientMsgId: clientMsgId,
        replyToId: reply?.id,
      );
      _resolveOptimistic(sent);
    } on ApiException catch (e) {
      _failOptimistic(clientMsgId);
      if (mounted) showAppSnack(context, e.message);
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _retry(ChatMessage message) async {
    if (message.state != MessageState.failed) return;
    final index = _indexOf(message);
    if (index < 0) return;
    setState(() {
      _messages[index] = message.copyWith(state: MessageState.sending);
      if (message.kind == 'image' || message.kind == 'video') {
        _uploadProgress[message.clientMsgId] = 0.05;
      }
    });
    try {
      if (message.kind == 'image') {
        final pendingHd = _pendingHdUploads[message.clientMsgId];
        if (pendingHd != null) {
          final imageId = await widget.api.uploadImageAsset(
            pendingHd.path,
            originalMode: pendingHd.original,
            clientRequestId: pendingHd.reqId,
            onProgress: (p) =>
                _setUploadProgress(message.clientMsgId, 0.05 + p * 0.78),
          );
          _setUploadProgress(message.clientMsgId, 0.88);
          await widget.api.waitForImageAssetReady(imageId);
          _setUploadProgress(message.clientMsgId, 0.96);
          final sent = await widget.api.sendImageAsset(
            _convId,
            imageId,
            clientMsgId: message.clientMsgId,
            replyToId: message.replyToId,
          );
          _pendingHdUploads.remove(message.clientMsgId);
          _uploadProgress.remove(message.clientMsgId);
          _resolveOptimistic(sent);
        } else {
          final local = (message.imageUrl ?? '').trim();
          final url = local.startsWith('http')
              ? local
              : await widget.api.uploadImage(
                  local,
                  onProgress: (p) =>
                      _setUploadProgress(message.clientMsgId, 0.05 + p * 0.87),
                );
          _setUploadProgress(message.clientMsgId, 0.96);
          final sent = await widget.api.sendImage(
            _convId,
            url,
            clientMsgId: message.clientMsgId,
            replyToId: message.replyToId,
          );
          _uploadProgress.remove(message.clientMsgId);
          _resolveOptimistic(sent);
        }
      } else if (message.kind == 'video') {
        final local = (message.imageUrl ?? '').trim();
        final url = local.startsWith('http')
            ? local
            : await widget.api.uploadVideo(
                local,
                onProgress: (p) =>
                    _setUploadProgress(message.clientMsgId, 0.05 + p * 0.89),
              );
        _setUploadProgress(message.clientMsgId, 0.96);
        final dur = int.tryParse(message.content.trim());
        final sent = await widget.api.sendVideo(
          _convId,
          url,
          durationSec: dur,
          clientMsgId: message.clientMsgId,
          replyToId: message.replyToId,
        );
        _uploadProgress.remove(message.clientMsgId);
        _resolveOptimistic(sent);
      } else if (message.kind == 'voice') {
        final local = (message.imageUrl ?? '').trim();
        final url = local.startsWith('http')
            ? local
            : await widget.api.uploadVoice(local);
        final dur = (int.tryParse(message.content.trim()) ?? 1).clamp(1, 60);
        final sent = await widget.api.sendVoice(
          _convId,
          url,
          durationSec: dur,
          clientMsgId: message.clientMsgId,
          replyToId: message.replyToId,
        );
        _resolveOptimistic(sent);
      } else {
        final sent = await widget.api.sendText(
          _convId,
          message.content,
          clientMsgId: message.clientMsgId,
          replyToId: message.replyToId,
        );
        _resolveOptimistic(sent);
      }
    } on ApiException catch (e) {
      _clearUploadProgress(message.clientMsgId);
      _failOptimistic(message.clientMsgId);
      if (mounted) showAppSnack(context, e.message);
    }
  }

  List<_Row> _buildRows() {
    final rows = <_Row>[];
    for (var i = 0; i < _messages.length; i++) {
      final message = _messages[i];
      final prev = i > 0 ? _messages[i - 1] : null;
      final next = i < _messages.length - 1 ? _messages[i + 1] : null;
      final mTime = message.createdAt;
      final pTime = prev?.createdAt;

      var newSection = false;
      if (i == 0) {
        newSection = true;
      } else if (mTime != null && pTime != null) {
        newSection = mTime.difference(pTime).inMinutes >= 5 ||
            !Fmt.sameDay(mTime, pTime);
      }
      if (newSection && mTime != null) {
        rows.add(_DividerRow(Fmt.chatDivider(mTime)));
      }

      final mine = message.senderPid == _myPid;
      final isSys = message.kind == 'system';
      final prevSame = !isSys &&
          prev != null &&
          prev.kind != 'system' &&
          !prev.recalled &&
          !newSection &&
          prev.senderPid == message.senderPid &&
          mTime != null &&
          pTime != null &&
          mTime.difference(pTime).inMinutes <= 3;
      var nextSame = false;
      if (!isSys &&
          next != null &&
          next.kind != 'system' &&
          !next.recalled &&
          next.senderPid == message.senderPid &&
          mTime != null &&
          next.createdAt != null) {
        final gap = next.createdAt!.difference(mTime).inMinutes;
        nextSame = gap <= 3 && Fmt.sameDay(next.createdAt!, mTime);
      }

      rows.add(_MessageRow(
        message: message,
        mine: mine,
        showAvatar: !prevSame,
        showName: !mine && _conv.type == 'group' && _conv.showMemberNicknames && !prevSame,
        showTime: !nextSame && !newSection,
        tail: !nextSame,
      ));
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final rows = _buildRows();
    final online = _status == 'connected';
    final conversation = _conv;
    final topPad = MediaQuery.paddingOf(context).top;
    final ann = conversation.type == 'group' ? (conversation.announcement ?? '').trim() : '';
    final annKey = ann.isNotEmpty ? '${conversation.id}|${conversation.announcementAt?.toIso8601String() ?? ann}' : '';
    final showAnnBanner = ann.isNotEmpty && annKey != _dismissedAnnKey;

    return Scaffold(
      backgroundColor: AppColors.bg,
      extendBodyBehindAppBar: true,
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(62),
        child: LiquidGlass(
          blur: 28,
          showBottomSeparator: true,
          child: SafeArea(
            bottom: false,
            child: SizedBox(
              height: 62,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  children: [
                    GlassIconButton(
                      tooltip: MaterialLocalizations.of(context)
                          .backButtonTooltip,
                      icon: Icons.arrow_back_ios_new_rounded,
                      size: 38,
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: SpringTap(
                        onTap: conversation.type == 'single'
                            ? () {
                                final peer = conversation.members
                                    .where((m) => m.pid != _myPid)
                                    .firstOrNull;
                                if (peer == null) return;
                                Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => FriendProfileScreen(
                                      api: widget.api,
                                      socket: widget.socket,
                                      pid: peer.pid,
                                      initialName: peer.name,
                                      initialAvatarUrl: peer.avatarUrl,
                                      fromChat: true,
                                    ),
                                  ),
                                );
                              }
                            : null,
                        pressedScale: 0.98,
                        child: Row(
                          children: [
                            AppAvatar(
                              name: conversation.displayName,
                              imageUrl: conversation.avatarUrl,
                              size: 36,
                              isGroup: conversation.type == 'group',
                              groupMembers: conversation.members,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          conversation.displayName.isEmpty
                                              ? '会话'
                                              : conversation.displayName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 16.5,
                                            letterSpacing: -0.25,
                                            fontWeight: FontWeight.w700,
                                            color: AppColors.ink,
                                          ),
                                        ),
                                      ),
                                      if (conversation.type == 'group')
                                        Text(
                                          ' (${conversation.members.length})',
                                          style: const TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w600,
                                            color: AppColors.slate500,
                                          ),
                                        ),
                                    ],
                                  ),
                                  if (conversation.type == 'group')
                                    Text(
                                      '${conversation.members.length} 位成员',
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        color: AppColors.slate500,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    GlassIconButton(
                      tooltip: '搜索聊天记录',
                      icon: _searching
                          ? Icons.close_rounded
                          : Icons.search_rounded,
                      size: 38,
                      onPressed: () {
                        setState(() {
                          _searching = !_searching;
                          if (!_searching) {
                            _searchCtrl.clear();
                            _searchHits = [];
                            _highlightedId = null;
                          }
                        });
                      },
                    ),
                    if (conversation.type == 'single') ...[
                      GlassIconButton(
                        tooltip: '语音通话',
                        icon: Icons.call_outlined,
                        size: 38,
                        onPressed: online ? () => _call(false) : null,
                      ),
                      GlassIconButton(
                        tooltip: '视频通话',
                        icon: Icons.videocam_outlined,
                        size: 38,
                        onPressed: online ? () => _call(true) : null,
                      ),
                    ],
                    GlassIconButton(
                      tooltip: conversation.type == 'group' ? '群聊信息' : '聊天信息',
                      icon: Icons.more_horiz_rounded,
                      size: 38,
                      onPressed: _openGroupSettings,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
      body: Column(
        children: [
          Expanded(
            child: ClipRect(
              child: Stack(
                children: [
                  Positioned(
                    top: -80,
                    left: -60,
                    child: IgnorePointer(
                      child: Container(
                        width: 240,
                        height: 240,
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: RadialGradient(
                            colors: [Color(0x1E007AFF), Color(0x00007AFF)],
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    bottom: 40,
                    right: -80,
                    child: IgnorePointer(
                      child: Container(
                        width: 240,
                        height: 240,
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: RadialGradient(
                            colors: [Color(0x1A5E5CE6), Color(0x005E5CE6)],
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned.fill(
                    child: _loading
                        ? const Center(
                            child: SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(strokeWidth: 2.4),
                            ),
                          )
                        : _messages.isEmpty
                            ? Center(
                                child: SingleChildScrollView(
                                  padding: EdgeInsets.only(
                                      top: topPad + 66, bottom: 24),
                                  child: const AppEmptyState(
                                    icon: Icons.chat_bubble_outline_rounded,
                                    title: '还没有消息',
                                    description: '发一条消息，开始这段对话吧。',
                                  ),
                                ),
                              )
                            : NotificationListener<ScrollMetricsNotification>(
                                onNotification: _onLayoutChange,
                                child: _buildMessageList(rows, topPad),
                              ),
                  ),
                  if (showAnnBanner)
                    Positioned(
                      top: topPad + 62,
                      left: 0,
                      right: 0,
                      child: LiquidGlass(
                        blur: 22,
                        tint: const Color(0xECF4F8FF),
                        showBottomSeparator: true,
                        padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
                        child: Row(
                          children: [
                            const Icon(Icons.campaign_outlined, size: 17, color: AppColors.accentText),
                            const SizedBox(width: 6),
                            Expanded(
                              child: GestureDetector(
                                onTap: _openGroupSettings,
                                child: Text(
                                  '群公告：$ann',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12.5, color: AppColors.ink),
                                ),
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                              icon: const Icon(Icons.close_rounded, size: 16, color: AppColors.slate500),
                              onPressed: () => setState(() => _dismissedAnnKey = annKey),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (_searching)
                    Positioned(
                      top: topPad + (showAnnBanner ? 102 : 62),
                      left: 0,
                      right: 0,
                      child: _buildInChatSearchBar(),
                    ),
                  if (!online)
                    Positioned(
                      top: topPad + (showAnnBanner ? 102 : 62) + (_searching ? 54 : 0),
                      left: 0,
                      right: 0,
                      child: _buildOfflineBanner(),
                    ),
                  if (!_loading && !_atBottom)
                    Positioned(
                      right: 16,
                      bottom: 12,
                      child: _buildJumpToBottom(),
                    ),
                  if (_recordingVoice)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: Center(child: _buildVoiceRecordingHud()),
                      ),
                    ),
                ],
              ),
            ),
          ),
          _buildInputBar(),
          if (_showEmoji)
            EmojiStickerPanel(
              api: widget.api,
              store: widget.store,
              onEmojiSelected: _insertEmoji,
              onStickerSelected: (s) {
                setState(() => _showEmoji = false);
                unawaited(_sendSticker(s));
              },
            ),
          if (_showPlusTray) _buildPlusTray(),
        ],
      ),
    );
  }

  Widget _buildInChatSearchBar() {
    final total = _searchHits.length;
    final label = _searchCtrl.text.trim().isEmpty
        ? ''
        : (total == 0 ? '0 条' : '${_searchIndex + 1}/$total');
    return LiquidGlass(
      blur: 24,
      tint: const Color(0xECFFFFFF),
      showBottomSeparator: true,
      padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
      child: Row(
        children: [
          const Icon(Icons.search_rounded, size: 18, color: AppColors.slate500),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _searchCtrl,
              autofocus: true,
              textInputAction: TextInputAction.search,
              style: const TextStyle(fontSize: 14),
              decoration: const InputDecoration(
                hintText: '搜索本会话本地记录',
                isDense: true,
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(vertical: 6),
              ),
            ),
          ),
          if (label.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(label,
                  style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppColors.slate500)),
            ),
          if (total > 1) ...[
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: '上一条',
              icon: const Icon(Icons.keyboard_arrow_up_rounded, size: 20),
              onPressed: () {
                final next = (_searchIndex + 1) % total;
                setState(() => _searchIndex = next);
                unawaited(_jumpToMessage(_searchHits[next].message.id));
              },
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: '下一条',
              icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 20),
              onPressed: () {
                final prev = (_searchIndex - 1 + total) % total;
                setState(() => _searchIndex = prev);
                unawaited(_jumpToMessage(_searchHits[prev].message.id));
              },
            ),
          ],
          if (_hasMore && !_loadingMore)
            TextButton(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minimumSize: const Size(0, 30),
              ),
              onPressed: _loadMore,
              child: const Text('拉取更早', style: TextStyle(fontSize: 12)),
            ),
        ],
      ),
    );
  }

  Widget _buildOfflineBanner() {
    return Container(
      key: const ValueKey('offline'),
      width: double.infinity,
      color: AppColors.warnBg,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      child: Row(
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: const BoxDecoration(
              color: AppColors.warn,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 7),
          const Expanded(
            child: Text(
              '连接已断开，正在自动重连…',
              style: TextStyle(fontSize: 11.5, color: AppColors.warnText),
            ),
          ),
          GestureDetector(
            onTap: () => widget.socket.ensureConnected(),
            child: const Text(
              '立即重试',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: AppColors.warnText,
                decoration: TextDecoration.underline,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // 仅在本来就在底部时跟随键盘和多行输入框，避免打断翻阅历史消息。
  bool _onLayoutChange(ScrollMetricsNotification event) {
    if (event.depth != 0) return false;
    final height = event.metrics.viewportDimension;
    if (_atBottom && _listHeight != null && height < _listHeight!) {
      _scrollToBottom(animate: false);
    }
    _listHeight = height;
    return false;
  }

  Widget _buildMessageList(List<_Row> rows, double topPad) {
    final showHistoryHeader = _hasMore || _loadingMore;
    final offset = showHistoryHeader ? 1 : 0;
    return ListView.builder(
      controller: _scroll,
      padding: EdgeInsets.only(top: topPad + (_searching ? 124 : 72), bottom: 14),
      itemCount: rows.length + offset,
      itemBuilder: (context, index) {
        if (showHistoryHeader && index == 0) return _buildHistoryHeader();
        final row = rows[index - offset];
        if (row is _DividerRow) return _buildDivider(row.label);
        final r = row as _MessageRow;
        final receipt = _receiptFor(r.message);
        final itemKey = r.message.id > 0
            ? _msgKeys.putIfAbsent(r.message.id, GlobalKey.new)
            : null;
        final memberByPid = _conv.members
            .where((m) => m.pid == r.message.senderPid)
            .firstOrNull;
        final resolvedAvatarUrl = r.mine
            ? (widget.store.myAvatar.isNotEmpty
                ? widget.store.myAvatar
                : (r.message.senderAvatar ?? memberByPid?.avatarUrl))
            : ((r.message.senderAvatar?.isNotEmpty ?? false)
                ? r.message.senderAvatar
                : (memberByPid?.avatarUrl ??
                    (_conv.type == 'single' ? _conv.avatarUrl : null)));
        final resolvedAvatarName = r.mine
            ? (widget.store.myName.isNotEmpty
                ? widget.store.myName
                : r.message.senderName)
            : (r.message.senderName.isNotEmpty
                ? r.message.senderName
                : (memberByPid?.name ?? _conv.displayName));
        return KeyedSubtree(
          key: itemKey,
          child: MessageBubble(
            message: r.message,
            mine: r.mine,
            group: _conv.type == 'group',
            showAvatar: r.showAvatar,
            showName: r.showName,
            showTime: r.showTime,
            tail: r.tail,
            avatarUrlOverride: resolvedAvatarUrl,
            avatarNameOverride: resolvedAvatarName,
            readLabel: receipt.label,
            readDone: receipt.done,
            highlighted: _highlightedId != null && _highlightedId == r.message.id,
            api: widget.api,
            serverBaseUrl: widget.api.baseUrl,
            authHeaders: widget.api.authHeaders,
            uploadProgress: _uploadProgress[r.message.clientMsgId],
            localVideoThumbPath: _localVideoMeta[r.message.clientMsgId]?.thumbPath,
            localVideoAspectRatio:
                _localVideoMeta[r.message.clientMsgId]?.aspectRatio,
            onDownload: () => _file(r.message),
            onImageTap: () => _openImageGallery(r.message),
            onVideoTap: () => _playVideo(r.message),
            onVoiceTap: () => _playVoice(r.message),
            voicePlaying: _playingVoiceId != null &&
                _playingVoiceId == _voiceKeyOf(r.message),
            onActionMenu: r.message.state == MessageState.sent &&
                    !r.message.recalled &&
                    r.message.kind != 'system'
                ? () => _showMessageActions(r.message)
                : null,
            onReplyTap: r.message.replyTo != null
                ? () => unawaited(_jumpToMessage(r.message.replyTo!.id))
                : null,
            onReceiptTap: receipt.tappable
                ? () => _showReadReceiptSheet(r.message)
                : null,
            onAvatarTap: r.mine
                ? () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => ProfileEditScreen(api: widget.api),
                      ),
                    )
                : () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => FriendProfileScreen(
                          api: widget.api,
                          socket: widget.socket,
                          pid: r.message.senderPid,
                          initialName: resolvedAvatarName,
                          initialAvatarUrl: resolvedAvatarUrl,
                          fromChat: _conv.type == 'single',
                        ),
                      ),
                    ),
            onRetry: r.message.state == MessageState.failed
                ? () => _retry(r.message)
                : null,
          ),
        );
      },
    );
  }

  Widget _buildHistoryHeader() {
    Widget child;
    if (_loadingMore) {
      child = const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 12,
            height: 12,
            child: CircularProgressIndicator(strokeWidth: 1.6),
          ),
          SizedBox(width: 6),
          Text(
            '正在加载更早的消息…',
            style: TextStyle(fontSize: 11, color: AppColors.slate500),
          ),
        ],
      );
    } else {
      child = TextButton(onPressed: _loadMore, child: const Text('加载更早的消息'));
    }
    return Center(child: child);
  }

  Widget _buildDivider(String label) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Center(
        child: Text(label,
            style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: AppColors.slate500)),
      ),
    );
  }

  Widget _buildJumpToBottom() {
    return SpringTap(
      onTap: () {
        _scrollToBottom();
        if (_pendingNew > 0) setState(() => _pendingNew = 0);
      },
      pressedScale: 0.90,
      haptic: true,
      child: LiquidGlass(
        borderRadius: BorderRadius.circular(22),
        blur: 22,
        tint: AppColors.glassBgStrong,
        boxShadow: AppColors.dockShadow,
        child: SizedBox(
          width: 42,
          height: 42,
          child: Stack(
            alignment: Alignment.center,
            children: [
              const Icon(
                Icons.arrow_downward_rounded,
                color: AppColors.iconMuted,
                size: 22,
              ),
              if (_pendingNew > 0)
                Positioned(
                  top: 3,
                  right: 3,
                  child: Container(
                    constraints: const BoxConstraints(minWidth: 16),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.accentFill,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      _pendingNew > 99 ? '99+' : '$_pendingNew',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 9,
                        height: 1.3,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildVoiceRecordingHud() {
    final bars = List.generate(5, (i) {
      final base = 10.0 + (i % 2 == 0 ? 4.0 : 0.0);
      final h = _cancelVoiceDrag
          ? 12.0
          : (base + _voiceAmplitude * (26.0 - (i - 2).abs() * 4.5))
              .clamp(8.0, 38.0);
      return AnimatedContainer(
        duration: const Duration(milliseconds: 110),
        width: 4.5,
        height: h,
        margin: const EdgeInsets.symmetric(horizontal: 3),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(3),
        ),
      );
    });
    final mm = (_voiceRecordSec ~/ 60).toString();
    final ss = (_voiceRecordSec % 60).toString().padLeft(2, '0');
    return Container(
      width: 172,
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
      decoration: BoxDecoration(
        color: _cancelVoiceDrag
            ? const Color(0xE8D9383A)
            : const Color(0xDE1E1E22),
        borderRadius: BorderRadius.circular(18),
        boxShadow: const [
          BoxShadow(
            color: Color(0x45000000),
            blurRadius: 24,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            _cancelVoiceDrag ? Icons.undo_rounded : Icons.mic_rounded,
            size: 38,
            color: Colors.white,
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 40,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: bars,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '$mm:$ss',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _cancelVoiceDrag ? '松开手指，取消发送' : '手指上滑，取消发送',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.9),
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWxCircleIconBtn({
    required String tooltip,
    required IconData icon,
    required VoidCallback? onTap,
    bool active = false,
  }) {
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        enabled: onTap != null,
        child: SpringTap(
          onTap: onTap,
          pressedScale: 0.90,
          haptic: true,
          child: Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: active ? AppColors.accentSoft : Colors.transparent,
              border: Border.all(
                color: active ? AppColors.accentFill : const Color(0xFF2B2F36),
                width: 1.5,
              ),
            ),
            child: Icon(
              icon,
              size: 20,
              color: active ? AppColors.accentText : const Color(0xFF1F2329),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildInputBar() {
    return Container(
      key: const ValueKey('chat-input-bar'),
      decoration: const BoxDecoration(
        color: Color(0xFFF7F7F7),
        border: Border(
          top: BorderSide(color: AppColors.separator, width: 0.5),
        ),
      ),
      child: SafeArea(
        top: false,
        bottom: !_showEmoji && !_showPlusTray,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_replyTarget != null) _buildReplyComposerBar(_replyTarget!),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 9),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  // 左侧：微信风格「语音 / 键盘」切换按钮
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: _buildWxCircleIconBtn(
                      tooltip: _voiceMode ? '切换文字输入' : '切换语音输入',
                      icon: _voiceMode
                          ? Icons.keyboard_alt_outlined
                          : Icons.rss_feed_rounded,
                      active: _voiceMode,
                      onTap: () {
                        if (_voiceMode) {
                          setState(() => _voiceMode = false);
                          _inputFocus.requestFocus();
                        } else {
                          _inputFocus.unfocus();
                          setState(() {
                            _voiceMode = true;
                            _showEmoji = false;
                            _showPlusTray = false;
                          });
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 8),

                  // 中央：文字输入框 或 「按住 说话」语音按压条
                  Expanded(
                    child: _voiceMode
                        ? Listener(
                            key: const ValueKey('wx-voice-hold-btn'),
                            onPointerDown: (e) {
                              unawaited(_startVoiceRecording(e.position.dy));
                            },
                            onPointerMove: (e) {
                              if (!_recordingVoice) return;
                              final shouldCancel =
                                  (_voicePointerStartY - e.position.dy) > 64;
                              if (shouldCancel != _cancelVoiceDrag) {
                                setState(() => _cancelVoiceDrag = shouldCancel);
                              }
                            },
                            onPointerUp: (_) {
                              unawaited(_finishVoiceRecording(cancel: false));
                            },
                            onPointerCancel: (_) {
                              unawaited(_finishVoiceRecording(cancel: true));
                            },
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 120),
                              height: 40,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: _recordingVoice
                                    ? const Color(0xFFDCDFE5)
                                    : Colors.white,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: AppColors.line2,
                                  width: 0.7,
                                ),
                              ),
                              child: Text(
                                _recordingVoice
                                    ? (_cancelVoiceDrag ? '松开 取消' : '松开 结束')
                                    : '按住 说话',
                                style: const TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF1F2329),
                                ),
                              ),
                            ),
                          )
                        : Container(
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: AppColors.line2,
                                width: 0.6,
                              ),
                            ),
                            child: TextField(
                              controller: _input,
                              focusNode: _inputFocus,
                              minLines: 1,
                              maxLines: MediaQuery.sizeOf(context).height < 500
                                  ? 2
                                  : 5,
                              textInputAction: TextInputAction.send,
                              style:
                                  const TextStyle(fontSize: 15.5, height: 1.4),
                              decoration: const InputDecoration(
                                hintText: '输入消息',
                                isDense: true,
                                filled: false,
                                contentPadding:
                                    EdgeInsets.fromLTRB(12, 10, 12, 10),
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                              ),
                              onSubmitted: (_) => _sendText(),
                            ),
                          ),
                  ),
                  const SizedBox(width: 8),

                  // 右侧 1：微信风格表情按钮
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: _buildWxCircleIconBtn(
                      tooltip: '表情与自定义表情包',
                      icon: _showEmoji
                          ? Icons.keyboard_alt_outlined
                          : Icons.sentiment_satisfied_alt_rounded,
                      active: _showEmoji,
                      onTap: () {
                        if (_showEmoji) {
                          setState(() => _showEmoji = false);
                          _inputFocus.requestFocus();
                        } else {
                          _inputFocus.unfocus();
                          setState(() {
                            _voiceMode = false;
                            _showPlusTray = false;
                            _showEmoji = true;
                          });
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 8),

                  // 右侧 2：无文本时显示「+」展开功能面板；有文本时切换为微信风格绿色「发送」按钮
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _input,
                    builder: (context, value, _) {
                      final canSend =
                          !_voiceMode && value.text.trim().isNotEmpty;
                      if (canSend) {
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: Tooltip(
                            message: '发送',
                            child: Semantics(
                              button: true,
                              label: '发送',
                              enabled: true,
                              child: SpringTap(
                                onTap: _sendText,
                                pressedScale: 0.92,
                                haptic: true,
                                child: Container(
                                  height: 36,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 14),
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF07C160),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: const Text(
                                    '发送',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      }
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 3),
                        child: _buildWxCircleIconBtn(
                          tooltip: '更多功能',
                          icon: _showPlusTray
                              ? Icons.close_rounded
                              : Icons.add_rounded,
                          active: _showPlusTray,
                          onTap: _uploading
                              ? null
                              : () {
                                  if (_showPlusTray) {
                                    setState(() => _showPlusTray = false);
                                  } else {
                                    _inputFocus.unfocus();
                                    setState(() {
                                      _voiceMode = false;
                                      _showEmoji = false;
                                      _showPlusTray = true;
                                    });
                                  }
                                },
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 微信风格底部「+」扩展功能面板（相册 / 拍摄 / 文件 / 语音通话 / 视频通话）。
  Widget _buildPlusTray() {
    final online = _status == 'connected';
    final items = <({
      IconData icon,
      String label,
      String tooltip,
      VoidCallback? onTap,
    })>[
      (
        icon: Icons.photo_library_outlined,
        label: '相册',
        tooltip: '发送图片',
        onTap: _uploading
            ? null
            : () {
                setState(() => _showPlusTray = false);
                unawaited(_sendImage(source: ImageSource.gallery));
              },
      ),
      (
        icon: Icons.photo_camera_outlined,
        label: '拍摄',
        tooltip: '拍摄照片或 15 秒视频',
        onTap: _uploading
            ? null
            : () {
                setState(() => _showPlusTray = false);
                unawaited(_showShootSheet());
              },
      ),
      (
        icon: Icons.folder_outlined,
        label: '文件',
        tooltip: '发送文件（最大 20 MB）',
        onTap: _uploading
            ? null
            : () {
                setState(() => _showPlusTray = false);
                unawaited(_file());
              },
      ),
      if (_conv.type == 'single') ...[
        (
          icon: Icons.call_outlined,
          label: '语音通话',
          tooltip: '发起语音通话',
          onTap: online
              ? () {
                  setState(() => _showPlusTray = false);
                  unawaited(_call(false));
                }
              : null,
        ),
        (
          icon: Icons.videocam_outlined,
          label: '视频通话',
          tooltip: '发起视频通话',
          onTap: online
              ? () {
                  setState(() => _showPlusTray = false);
                  unawaited(_call(true));
                }
              : null,
        ),
      ],
    ];

    return Container(
      key: const ValueKey('wx-plus-tray'),
      color: const Color(0xFFF7F7F7),
      child: SafeArea(
        top: false,
        child: Container(
          decoration: const BoxDecoration(
            border: Border(top: BorderSide(color: AppColors.separator, width: 0.5)),
          ),
          padding: const EdgeInsets.fromLTRB(22, 20, 22, 22),
          child: GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: items.length,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 4,
              mainAxisSpacing: 14,
              crossAxisSpacing: 12,
              mainAxisExtent: 86,
            ),
            itemBuilder: (context, idx) {
              final item = items[idx];
              return Tooltip(
                message: item.tooltip,
                child: Semantics(
                  button: true,
                  label: item.tooltip,
                  enabled: item.onTap != null,
                  child: SpringTap(
                    onTap: item.onTap,
                    pressedScale: 0.92,
                    haptic: true,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 56,
                          height: 56,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(14),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x0A000000),
                                blurRadius: 8,
                                offset: Offset(0, 2),
                              ),
                            ],
                          ),
                          alignment: Alignment.center,
                          child: Icon(
                            item.icon,
                            size: 26,
                            color: item.onTap == null
                                ? AppColors.slate400
                                : const Color(0xFF1F2329),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          item.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFF5C6068),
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
    );
  }

  Widget _buildReplyComposerBar(ChatMessage target) {
    final preview = target.toReplyPreview();
    return Container(
      key: const ValueKey('reply-compose-bar'),
      padding: const EdgeInsets.fromLTRB(14, 7, 8, 7),
      decoration: const BoxDecoration(
        color: Color(0xFFEEF1F7),
        border: Border(bottom: BorderSide(color: AppColors.line2, width: 0.5)),
      ),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 28,
            decoration: BoxDecoration(
              color: AppColors.accent,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '回复 ${preview.senderName}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.accentText,
                  ),
                ),
                Text(
                  preview.displayText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppColors.slate600,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            icon: const Icon(Icons.close_rounded,
                size: 18, color: AppColors.slate500),
            tooltip: '取消引用',
            onPressed: () => setState(() => _replyTarget = null),
          ),
        ],
      ),
    );
  }
}

sealed class _Row {
  const _Row();
}

class _DividerRow extends _Row {
  final String label;
  const _DividerRow(this.label);
}

class _MessageRow extends _Row {
  final ChatMessage message;
  final bool mine;
  final bool showAvatar;
  final bool showName;
  final bool showTime;
  final bool tail;

  const _MessageRow({
    required this.message,
    required this.mine,
    required this.showAvatar,
    required this.showName,
    required this.showTime,
    required this.tail,
  });
}
