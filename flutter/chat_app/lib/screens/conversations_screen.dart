import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../api.dart';
import '../chat_socket.dart';
import '../models.dart';
import '../store.dart';
import '../theme.dart';
import '../utils/format.dart';
import '../utils/ui.dart';
import '../widgets/app_avatar.dart';
import '../widgets/contacts_sheet.dart';
import '../widgets/empty_state.dart';
import '../widgets/sheet_parts.dart';
import '../widgets/update_dialog.dart';
import 'chat_screen.dart';
import 'login_screen.dart';
import 'settings_screen.dart';

class ConversationsScreen extends StatefulWidget {
  final AuthStore store;

  final ChatSocket Function(AuthStore store)? createSocket;

  const ConversationsScreen(
      {super.key, required this.store, this.createSocket});

  @override
  State<ConversationsScreen> createState() => _ConversationsScreenState();
}

class _ConversationsScreenState extends State<ConversationsScreen>
    with WidgetsBindingObserver {
  late final ApiClient api;
  late final ChatSocket socket;
  final _searchController = TextEditingController();

  StreamSubscription<ChatMessage>? _messageSub;
  StreamSubscription<String>? _statusSub;
  StreamSubscription<int>? _openConvSub;
  StreamSubscription<UpdateInfo>? _updateSub;
  String? _shownUpdateVersion;
  Timer? _reloadTimer;
  Timer? _searchDebounce;

  List<Conversation> _items = [];
  bool _loading = true;
  bool _fetching = false;
  bool _refreshAgain = false;
  int? _openId;
  bool _leaving = false;
  String _query = '';
  String _status = 'connecting';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    socket = widget.createSocket?.call(widget.store) ??
        ChatSocket(
            api: ApiClient(baseUrl: widget.store.baseUrl, store: widget.store));
    api = socket.api;
    _status = socket.lastStatus;
    if ((Platform.isAndroid || Platform.isIOS) && widget.store.alerts) {
      ChatSocket.device.invokeMethod('notifications', true);
    }
    if (Platform.isIOS) {
      unawaited(socket.syncCachedPushTokens());
    }
    _openConvSub = socket.openConversations.listen((convId) {
      if (!mounted) return;
      final match = _items.where((c) => c.id == convId);
      if (match.isNotEmpty) {
        _open(match.first);
      } else {
        unawaited(_load().then((_) {
          if (!mounted) return;
          final refreshed = _items.where((c) => c.id == convId);
          if (refreshed.isNotEmpty) _open(refreshed.first);
        }));
      }
    });
    _messageSub = socket.messages.listen((msg) {
      _scheduleReload();
      if (!widget.store.alerts ||
          !Platform.isAndroid ||
          msg.senderPid == widget.store.myPid) {
        return;
      }
      final visible =
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
      if (!visible || msg.conversationId != _openId) {
        ChatSocket.device.invokeMethod('notify', '${msg.senderName} 发来一条消息');
      }
    });
    _statusSub = socket.status.listen((value) {
      if (!mounted) return;
      setState(() => _status = value);
      if (value == 'connected') _load();
      if (value == 'revoked') _logout();
    });
    _updateSub = socket.updates.listen(_promptUpdate);
    _searchController.addListener(_onSearchChanged);
    _load();
    socket.connect();
    unawaited(_checkForUpdate());
  }

  Future<void> _checkForUpdate() async {
    try {
      final info = await api.checkUpdate();
      if (mounted && info.hasUpdate) _promptUpdate(info);
    } catch (_) {
      // 静默忽略启动更新检查失败，避免打断正常聊天。
    }
  }

  void _promptUpdate(UpdateInfo info) {
    if (!mounted || _leaving || info.latestVersion.isEmpty) return;
    if (_shownUpdateVersion == info.latestVersion) return;
    _shownUpdateVersion = info.latestVersion;
    showUpdateDialog(
      context,
      info: info,
      socket: socket,
      proxy: widget.store.proxy,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _reloadTimer?.cancel();
    _searchDebounce?.cancel();
    _messageSub?.cancel();
    _statusSub?.cancel();
    _openConvSub?.cancel();
    _updateSub?.cancel();
    _searchController.dispose();
    socket.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      socket.ensureConnected();
      _load();
    }
  }

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 120), () {
      if (!mounted) return;
      setState(() => _query = _searchController.text.trim());
    });
  }

  void _scheduleReload() {
    _reloadTimer?.cancel();
    _reloadTimer = Timer(const Duration(milliseconds: 250), _load);
  }

  Future<void> _load() async {
    if (_leaving || !mounted) return;
    if (_fetching) {
      _refreshAgain = true;
      return;
    }
    _fetching = true;
    try {
      final items = await api.conversations();
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      if (e.message.contains('登录') || e.message.contains('未开通')) {
        await _logout();
      } else {
        showAppSnack(context, e.message);
      }
    } finally {
      _fetching = false;
      if (_refreshAgain && mounted) {
        _refreshAgain = false;
        _scheduleReload();
      }
    }
  }

  Future<void> _logout() async {
    if (_leaving) return;
    _leaving = true;
    if (Platform.isAndroid) {
      await ChatSocket.device.invokeMethod('notifications', false);
    }
    if (Platform.isIOS) {
      try {
        await api.unregisterPushDevice();
      } catch (_) {}
      try {
        await ChatSocket.device.invokeMethod('notifications', false);
      } catch (_) {}
    }
    unawaited(api.logout().catchError((_) {}));
    await widget.store.clear();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => LoginScreen(store: widget.store)),
      (_) => false,
    );
  }

  Future<void> _confirmLogout() async {
    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 10, bottom: 4),
                child: SheetHandle(),
              ),
              const SizedBox(height: 22),
              const Text(
                '退出登录',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                '退出后需要重新输入账号密码，聊天记录不会丢失。',
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 12.5, height: 1.5, color: AppColors.slate500),
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(ctx).pop(false),
                      child: const Text('取消'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(ctx).pop(true),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.critText,
                        backgroundColor: AppColors.card,
                        side: BorderSide(
                          color: AppColors.crit.withValues(alpha: 0.35),
                        ),
                      ),
                      child: const Text('退出登录'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (confirmed == true) await _logout();
  }

  Future<void> _open(Conversation conversation) async {
    FocusScope.of(context).unfocus();
    _openId = conversation.id;
    if (Platform.isIOS) {
      unawaited(ChatSocket.device
          .invokeMethod('setActiveConversation', conversation.id));
    }
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          api: api,
          socket: socket,
          store: widget.store,
          conversation: conversation,
        ),
      ),
    );
    _openId = null;
    if (Platform.isIOS) {
      unawaited(ChatSocket.device.invokeMethod('setActiveConversation', null));
    }
    if (mounted) _load();
  }

  Future<void> _showNewChatSheet() async {
    FocusScope.of(context).unfocus();
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 10, bottom: 4),
                child: SheetHandle(),
              ),
              const SizedBox(height: 14),
              const Text(
                '开始新对话',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                '选择一种方式与同事沟通',
                style: TextStyle(fontSize: 12, color: AppColors.slate500),
              ),
              const SizedBox(height: 16),
              ActionTile(
                icon: Icons.person_outline,
                title: '发起单聊',
                subtitle: '与一位成员开始一对一聊天',
                onTap: () => Navigator.of(ctx).pop('single'),
              ),
              const SizedBox(height: 10),
              ActionTile(
                icon: Icons.groups_outlined,
                title: '新建群聊',
                subtitle: '邀请多位成员建立群组',
                onTap: () => Navigator.of(ctx).pop('group'),
              ),
            ],
          ),
        ),
      ),
    );
    if (action == 'single') await _startSingle();
    if (action == 'group') await _startGroup();
  }

  Future<void> _startSingle() async {
    try {
      final result = await showModalBottomSheet<List<Contact>>(
        context: context,
        isScrollControlled: true,
        builder: (_) => ContactsSheet(
          api: api,
          multi: false,
          excludePid: widget.store.myPid,
        ),
      );
      if (result == null || result.isEmpty) return;
      final conversation = await api.createSingle(result.first.pid);
      _open(conversation);
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    }
  }

  Future<void> _startGroup() async {
    try {
      final result = await showModalBottomSheet<Map<String, dynamic>>(
        context: context,
        isScrollControlled: true,
        builder: (_) => ContactsSheet(
          api: api,
          multi: true,
          excludePid: widget.store.myPid,
        ),
      );
      if (result == null) return;
      final pids = (result['pids'] as List<dynamic>? ?? []).cast<String>();
      if (pids.isEmpty) return;
      final conversation =
          await api.createGroup(result['name'] as String? ?? '', pids);
      _open(conversation);
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    }
  }

  List<Conversation> get _filtered {
    final q = _query.toLowerCase();
    if (q.isEmpty) return _items;
    return _items.where((c) {
      if (c.displayName.toLowerCase().contains(q)) return true;
      if ((c.lastMessage ?? '').toLowerCase().contains(q)) return true;
      return c.members.any((m) => m.name.toLowerCase().contains(q));
    }).toList();
  }

  bool get _online => _status == 'connected';

  @override
  Widget build(BuildContext context) {
    final items = _filtered;
    return Scaffold(
      backgroundColor: AppColors.card,
      appBar: AppBar(
        centerTitle: false,
        titleSpacing: 20,
        toolbarHeight: 68,
        title: const Text('消息',
            style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700)),
        actions: [
          _buildStatus(),
          PopupMenuButton<String>(
            tooltip: '更多选项',
            icon: const Icon(Icons.more_horiz_rounded),
            onSelected: (action) async {
              if (action == 'logout') return _confirmLogout();
              await Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => SettingsScreen(api: api, socket: socket),
              ));
              if (mounted) _load();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'settings', child: Text('个人与系统设置')),
              PopupMenuItem(
                  value: 'logout',
                  child: Text('退出登录',
                      style: TextStyle(color: AppColors.critText))),
            ],
          ),
          IconButton(
            icon: const Icon(Icons.edit_square, size: 23),
            onPressed: _showNewChatSheet,
            tooltip: '开始新对话',
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            _buildSearchBar(),
            Expanded(
              child: _loading
                  ? const _ConversationSkeleton()
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: items.isEmpty
                          ? _buildEmptyArea()
                          : ListView.separated(
                              physics: const AlwaysScrollableScrollPhysics(),
                              keyboardDismissBehavior:
                                  ScrollViewKeyboardDismissBehavior.onDrag,
                              padding: const EdgeInsets.only(bottom: 20),
                              itemCount: items.length,
                              separatorBuilder: (_, __) =>
                                  const Divider(indent: 82),
                              itemBuilder: (_, index) =>
                                  _buildConversationTile(items[index]),
                            ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchBar() {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(13),
      borderSide: BorderSide.none,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: TextField(
        controller: _searchController,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: '搜索会话、成员或消息',
          fillColor: AppColors.fill,
          border: border,
          enabledBorder: border,
          focusedBorder: border,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 10),
          prefixIconConstraints:
              const BoxConstraints(minWidth: 40, minHeight: 42),
          prefixIcon: const Icon(Icons.search_rounded,
              size: 22, color: AppColors.slate500),
          suffixIconConstraints: const BoxConstraints(maxHeight: 42),
          suffixIcon: _searchController.text.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.cancel,
                      size: 19, color: AppColors.slate500),
                  tooltip: '清空搜索',
                  onPressed: _searchController.clear,
                ),
        ),
      ),
    );
  }

  Widget _buildStatus() {
    return InkWell(
      borderRadius: BorderRadius.circular(22),
      onTap: _online ? null : () => socket.ensureConnected(),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 14),
        child: Row(
          children: [
            Icon(Icons.circle,
                size: 8, color: _online ? AppColors.ok : AppColors.warn),
            const SizedBox(width: 5),
            Text(
              _online ? '在线' : '重连中',
              style: const TextStyle(fontSize: 12, color: AppColors.slate500),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyArea() {
    if (_items.isNotEmpty) {
      // 有会话但被搜索条件过滤掉了
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 140),
          AppEmptyState(
            icon: Icons.search_off,
            title: '没有匹配的会话',
            description: '换个关键词试试，或清空搜索查看全部会话。',
          ),
        ],
      );
    }
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        SizedBox(height: MediaQuery.sizeOf(context).height * 0.14),
        AppEmptyState(
          icon: Icons.chat_bubble_outline,
          title: '还没有会话',
          description: '发起单聊或新建群聊，和同事开始沟通。',
          action: Column(
            children: [
              SizedBox(
                width: 200,
                child: FilledButton.icon(
                  onPressed: _startSingle,
                  icon: const Icon(Icons.person_add_outlined, size: 18),
                  label: const Text('发起单聊'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(44),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: 200,
                child: OutlinedButton.icon(
                  onPressed: _startGroup,
                  icon: const Icon(Icons.groups_outlined, size: 18),
                  label: const Text('新建群聊'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(44),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildConversationTile(Conversation item) {
    final unread = item.unread;
    final preview = item.lastMessage?.trim() ?? '';
    return InkWell(
      onTap: () => _open(item),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
        child: Row(
          children: [
            AppAvatar(
              name: item.displayName,
              imageUrl: item.avatarUrl,
              size: 52,
              isGroup: item.type == 'group',
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          item.displayName.isEmpty ? '未命名会话' : item.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight:
                                unread > 0 ? FontWeight.w700 : FontWeight.w600,
                            color: AppColors.ink,
                          ),
                        ),
                      ),
                      if (item.lastMessageAt != null) ...[
                        const SizedBox(width: 8),
                        Text(Fmt.listTime(item.lastMessageAt!),
                            style: const TextStyle(
                                fontSize: 12, color: AppColors.slate500)),
                      ],
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          preview.isEmpty ? '暂无消息' : preview,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            color: unread > 0
                                ? AppColors.ink2
                                : AppColors.slate500,
                          ),
                        ),
                      ),
                      if (unread > 0) ...[
                        const SizedBox(width: 8),
                        Container(
                          constraints: const BoxConstraints(minWidth: 21),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: AppColors.primary,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            unread > 99 ? '99+' : '$unread',
                            semanticsLabel: '$unread 条未读消息',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                fontSize: 12,
                                height: 1.42,
                                fontWeight: FontWeight.w600,
                                color: Colors.white),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 列表加载骨架：呼吸动画避免空白闪烁。
class _ConversationSkeleton extends StatefulWidget {
  const _ConversationSkeleton();

  @override
  State<_ConversationSkeleton> createState() => _ConversationSkeletonState();
}

class _ConversationSkeletonState extends State<_ConversationSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final opacity =
            0.45 + 0.45 * Curves.easeInOut.transform(_controller.value);
        return Opacity(
          opacity: opacity,
          child: ListView.separated(
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: 18),
            itemCount: 6,
            separatorBuilder: (_, __) => const Divider(indent: 64),
            itemBuilder: (_, __) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 13),
              child: Row(
                children: [
                  Container(
                    width: 52,
                    height: 52,
                    decoration: const BoxDecoration(
                      color: AppColors.slate200,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 110,
                              height: 12,
                              decoration: BoxDecoration(
                                color: AppColors.slate200,
                                borderRadius: BorderRadius.circular(6),
                              ),
                            ),
                            const Spacer(),
                            Container(
                              width: 32,
                              height: 10,
                              decoration: BoxDecoration(
                                color: AppColors.slate100,
                                borderRadius: BorderRadius.circular(5),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          height: 10,
                          decoration: BoxDecoration(
                            color: AppColors.slate100,
                            borderRadius: BorderRadius.circular(5),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
