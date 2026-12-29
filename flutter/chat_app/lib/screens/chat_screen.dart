import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../api.dart';
import '../chat_socket.dart';
import '../models.dart';
import '../store.dart';
import '../theme.dart';
import '../utils/format.dart';
import '../utils/ui.dart';
import '../widgets/app_avatar.dart';
import '../widgets/empty_state.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/message_bubble.dart';
import 'friend_profile_screen.dart';

class ChatScreen extends StatefulWidget {
  final ApiClient api;
  final ChatSocket socket;
  final AuthStore store;
  final Conversation conversation;

  const ChatScreen({
    super.key,
    required this.api,
    required this.socket,
    required this.store,
    required this.conversation,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  StreamSubscription<ChatMessage>? _messageSub;
  StreamSubscription<String>? _statusSub;

  List<ChatMessage> _messages = [];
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

  int get _convId => widget.conversation.id;
  String get _myPid => widget.store.myPid;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _status = widget.socket.lastStatus;
    _messageSub = widget.socket.messages
        .where((message) => message.conversationId == _convId)
        .listen(_onIncoming);
    _statusSub = widget.socket.status.listen((value) {
      if (!mounted) return;
      setState(() => _status = value);
      if (value == 'connected' && !_loading) _load();
    });
    _scroll.addListener(_onScroll);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _messageSub?.cancel();
    _statusSub?.cancel();
    _scroll.removeListener(_onScroll);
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
      setState(() {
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
      if (_atBottom) _scrollToBottom(animate: false);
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
      final existingIds = _messages.map((m) => m.id).toSet();
      final older =
          page.messages.where((m) => !existingIds.contains(m.id)).toList();
      setState(() {
        _messages = [...older, ..._messages];
        _hasMore = page.hasMore;
        _loadingMore = false;
      });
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
    if (wasAtBottom) _scrollToBottom();
    if (message.senderPid != _myPid && message.id > 0) {
      _markRead(message.id);
    }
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
    _input.clear();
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
    ));
    try {
      final sent =
          await widget.api.sendText(_convId, text, clientMsgId: clientMsgId);
      _resolveOptimistic(sent);
    } on ApiException catch (e) {
      _failOptimistic(clientMsgId);
      if (mounted) showAppSnack(context, e.message);
    }
  }

  Future<void> _call(bool video) async {
    try {
      await widget.socket
          .startCall(_convId, widget.conversation.displayName, video);
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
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
        final sent =
            await widget.api.sendFile(_convId, file['name'], file['bytes']);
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

  Future<void> _sendImage() async {
    if (_uploading) return;
    XFile? picked;
    try {
      picked = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        imageQuality: 82,
        maxWidth: 1600,
      );
    } catch (_) {
      if (mounted) showAppSnack(context, '无法打开相册，请检查系统权限');
      return;
    }
    if (picked == null) return;

    final clientMsgId = ApiClient.newClientMsgId();
    _appendOptimistic(ChatMessage(
      id: --_tempId,
      conversationId: _convId,
      senderPid: _myPid,
      senderName: widget.store.myName,
      kind: 'image',
      content: '',
      imageUrl: picked.path,
      clientMsgId: clientMsgId,
      createdAt: DateTime.now(),
      state: MessageState.sending,
    ));
    setState(() => _uploading = true);
    try {
      final url = await widget.api.uploadImage(picked.path);
      if (url.isEmpty) throw ApiException('图片上传失败');
      final sent =
          await widget.api.sendImage(_convId, url, clientMsgId: clientMsgId);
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
    });
    try {
      if (message.kind == 'image') {
        final local = (message.imageUrl ?? '').trim();
        final url = local.startsWith('http')
            ? local
            : await widget.api.uploadImage(local);
        final sent = await widget.api
            .sendImage(_convId, url, clientMsgId: message.clientMsgId);
        _resolveOptimistic(sent);
      } else {
        final sent = await widget.api.sendText(_convId, message.content,
            clientMsgId: message.clientMsgId);
        _resolveOptimistic(sent);
      }
    } on ApiException catch (e) {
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
      final prevSame = prev != null &&
          !newSection &&
          prev.senderPid == message.senderPid &&
          mTime != null &&
          pTime != null &&
          mTime.difference(pTime).inMinutes <= 3;
      var nextSame = false;
      if (next != null &&
          next.senderPid == message.senderPid &&
          mTime != null &&
          next.createdAt != null) {
        final gap = next.createdAt!.difference(mTime).inMinutes;
        nextSame = gap <= 3 && Fmt.sameDay(next.createdAt!, mTime);
      }

      rows.add(_MessageRow(
        message: message,
        mine: mine,
        showAvatar: !mine && !prevSame,
        showName: !mine && widget.conversation.type == 'group' && !prevSame,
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
    final conversation = widget.conversation;
    final topPad = MediaQuery.paddingOf(context).top;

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
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Text(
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
                  if (!online)
                    Positioned(
                      top: topPad + 62,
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
                ],
              ),
            ),
          ),
          _buildInputBar(),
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
      padding: EdgeInsets.only(top: topPad + 72, bottom: 14),
      itemCount: rows.length + offset,
      itemBuilder: (context, index) {
        if (showHistoryHeader && index == 0) return _buildHistoryHeader();
        final row = rows[index - offset];
        if (row is _DividerRow) return _buildDivider(row.label);
        final r = row as _MessageRow;
        return MessageBubble(
          message: r.message,
          mine: r.mine,
          group: widget.conversation.type == 'group',
          showAvatar: r.showAvatar,
          showName: r.showName,
          showTime: r.showTime,
          tail: r.tail,
          onDownload: () => _file(r.message),
          onAvatarTap: r.mine
              ? null
              : () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => FriendProfileScreen(
                        api: widget.api,
                        socket: widget.socket,
                        pid: r.message.senderPid,
                        initialName: r.message.senderName,
                        initialAvatarUrl: r.message.senderAvatar,
                        fromChat: false,
                      ),
                    ),
                  ),
          onRetry: r.message.state == MessageState.failed
              ? () => _retry(r.message)
              : null,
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

  Widget _buildInputBar() {
    return Container(
      key: const ValueKey('chat-input-bar'),
      decoration: const BoxDecoration(
        color: Color(0xFFF6F7FA),
        border: Border(
          top: BorderSide(color: AppColors.separator, width: 0.5),
        ),
        boxShadow: [
          BoxShadow(
            color: Color(0x0A0F1423),
            blurRadius: 10,
            offset: Offset(0, -2),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Tooltip(
                message: '发送文件（最大 20 MB）',
                child: Semantics(
                  button: true,
                  label: '发送文件（最大 20 MB）',
                  enabled: !_uploading,
                  child: SpringTap(
                    onTap: _uploading ? null : () => _file(),
                    pressedScale: 0.90,
                    haptic: true,
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: const BoxDecoration(
                        color: AppColors.fill2,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.attach_file_rounded,
                          size: 20, color: AppColors.ink2),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Tooltip(
                message: '发送图片',
                child: Semantics(
                  button: true,
                  label: '发送图片',
                  enabled: !_uploading,
                  child: SpringTap(
                    onTap: _uploading ? null : _sendImage,
                    pressedScale: 0.90,
                    haptic: true,
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: const BoxDecoration(
                        color: AppColors.fill2,
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: _uploading
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.image_outlined,
                              size: 21, color: AppColors.ink2),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Container(
                  decoration: BoxDecoration(
                    color: AppColors.card,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: AppColors.line2, width: 0.6),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _input,
                          minLines: 1,
                          maxLines:
                              MediaQuery.sizeOf(context).height < 500 ? 2 : 5,
                          textInputAction: TextInputAction.send,
                          style: const TextStyle(fontSize: 15.5, height: 1.4),
                          decoration: const InputDecoration(
                            hintText: '输入消息',
                            isDense: true,
                            filled: false,
                            contentPadding:
                                EdgeInsets.fromLTRB(14, 11, 4, 11),
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                          ),
                          onSubmitted: (_) => _sendText(),
                        ),
                      ),
                      ValueListenableBuilder<TextEditingValue>(
                        valueListenable: _input,
                        builder: (context, value, _) {
                          final canSend = value.text.trim().isNotEmpty;
                          return Padding(
                            padding: const EdgeInsets.all(3),
                            child: Tooltip(
                              message: '发送',
                              child: Semantics(
                                button: true,
                                label: '发送',
                                enabled: canSend,
                                child: SpringTap(
                                  onTap: canSend ? _sendText : null,
                                  pressedScale: 0.86,
                                  haptic: true,
                                  child: AnimatedScale(
                                    scale: canSend ? 1.0 : 0.90,
                                    duration: const Duration(milliseconds: 220),
                                    curve: Curves.easeOutBack,
                                    child: AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 180),
                                      width: 34,
                                      height: 34,
                                      decoration: BoxDecoration(
                                        gradient: canSend
                                            ? const LinearGradient(
                                                begin: Alignment.topCenter,
                                                end: Alignment.bottomCenter,
                                                colors: [
                                                  AppColors.accent,
                                                  AppColors.accentFill,
                                                ],
                                              )
                                            : null,
                                        color: canSend ? null : AppColors.fill,
                                        shape: BoxShape.circle,
                                        boxShadow: canSend
                                            ? const [
                                                BoxShadow(
                                                  color: Color(0x400071EC),
                                                  blurRadius: 10,
                                                  offset: Offset(0, 3),
                                                ),
                                              ]
                                            : null,
                                      ),
                                      child: Icon(
                                        Icons.arrow_upward_rounded,
                                        size: 20,
                                        color: canSend
                                            ? Colors.white
                                            : AppColors.slate400,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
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
