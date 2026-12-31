import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../chat_socket.dart';
import '../config.dart';
import '../local_message_store.dart';
import '../models.dart';
import '../store.dart';
import '../theme.dart';
import '../utils/format.dart';
import '../utils/qr_payload.dart';
import '../utils/ui.dart';
import '../widgets/app_avatar.dart';
import '../widgets/contacts_sheet.dart';
import '../widgets/empty_state.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/sheet_parts.dart';
import '../widgets/update_dialog.dart';
import 'admin_screen.dart';
import 'chat_screen.dart';
import 'friend_profile_screen.dart';
import 'login_screen.dart';
import 'profile_edit_screen.dart';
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
  late final LocalMessageStore localStore;
  final _searchController = TextEditingController();
  final _contactSearchController = TextEditingController();

  StreamSubscription<ChatMessage>? _messageSub;
  StreamSubscription<RecallEvent>? _recallSub;
  StreamSubscription<ReadReceiptEvent>? _readSub;
  StreamSubscription<void>? _dirSub;
  StreamSubscription<ConversationUpdatedEvent>? _convSub;
  StreamSubscription<String>? _statusSub;
  StreamSubscription<int>? _openConvSub;
  StreamSubscription<UpdateInfo>? _updateSub;
  bool _warmingLocalCache = false;
  String? _shownUpdateVersion;
  Timer? _reloadTimer;
  Timer? _searchDebounce;
  Timer? _bgCheckTimer;
  bool _bgFreezeDetected = false;
  bool _freezeBannerDismissed = false;
  String _oemHint = '';

  int _tab = 0; // 0: 消息, 1: 通讯录, 2: 我
  List<Conversation> _items = [];
  List<Contact> _contacts = [];
  List<OrgGroup> _orgGroups = [];
  bool _contactsLoaded = false;
  bool _loadingContacts = false;
  String _contactQuery = '';
  UserProfile? _myProfile;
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
    localStore = LocalMessageStore(
      accountKey: LocalMessageStore.safeKey(
          widget.store.baseUrl, widget.store.myPid),
      inMemoryOnly: widget.createSocket != null,
    );
    unawaited(localStore.init().then((_) {
      if (mounted) {
        setState(() {});
        unawaited(_warmLocalCache());
      }
    }));
    _status = socket.lastStatus;
    if (Platform.isAndroid) {
      unawaited(_syncNativeAuth());
      unawaited(_refreshBgHealth());
    }
    if ((Platform.isAndroid || Platform.isIOS) && widget.store.alerts) {
      unawaited(ChatSocket.device
          .invokeMethod('notifications', true)
          .catchError((_) {}));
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
      localStore.upsert(msg.conversationId, [msg]);
      _scheduleReload();
      if (!widget.store.alerts ||
          !Platform.isAndroid ||
          msg.kind == 'system' ||
          msg.senderPid == widget.store.myPid) {
        return;
      }
      final roomMatch = _items.where((c) => c.id == msg.conversationId);
      if (roomMatch.isNotEmpty && roomMatch.first.muted) return;
      final visible =
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
      if (!visible || msg.conversationId != _openId) {
        final preview = msg.kind == 'image'
            ? '[图片]'
            : (msg.kind == 'video'
                ? '[视频]'
                : (msg.kind == 'voice'
                    ? '[语音]'
                    : (msg.kind == 'sticker'
                        ? '[动画表情]'
                        : (msg.kind == 'file' ? '[文件]' : '发来新消息'))));
        ChatSocket.device.invokeMethod('notify', {
          'title': msg.senderName.isEmpty ? 'WenHeChat' : msg.senderName,
          'body': preview,
          'conversationId': msg.conversationId,
          'messageId': msg.id,
        });
      }
    });
    _recallSub = socket.recalls.listen((e) {
      localStore.markRecalled(e.conversationId, e.messageId, e.recalledAt);
      _scheduleReload();
    });
    _readSub = socket.readReceipts.listen((_) {
      _scheduleReload();
    });
    _dirSub = socket.directoryUpdates.listen((_) {
      if (!mounted) return;
      unawaited(_loadContacts());
      unawaited(_loadMyProfile());
    });
    _convSub = socket.conversationUpdates.listen((_) {
      _scheduleReload();
    });
    _statusSub = socket.status.listen((value) {
      if (!mounted) return;
      setState(() => _status = value);
      if (value == 'connected') _load();
      if (value == 'revoked') _logout();
    });
    _updateSub = socket.updates.listen(_promptUpdate);
    _searchController.addListener(_onSearchChanged);
    _contactSearchController.addListener(() {
      if (!mounted) return;
      setState(() => _contactQuery = _contactSearchController.text.trim());
    });
    _load();
    unawaited(_loadMyProfile());
    socket.connect();
    unawaited(_checkForUpdate());
  }

  Future<void> _loadMyProfile() async {
    try {
      final p = await api.myProfile();
      if (!mounted) return;
      setState(() => _myProfile = p);
      if ((p.avatarUrl ?? '').isNotEmpty) {
        AppAvatar.precacheAll(context, [p.avatarUrl]);
      }
    } catch (_) {
      // 忽略静默拉取失败，保留本地缓存资料。
    }
  }

  Future<void> _loadContacts() async {
    if (_loadingContacts || !mounted) return;
    setState(() => _loadingContacts = true);
    try {
      final results = await Future.wait<dynamic>([
        api.contacts(''),
        api.orgGroups().catchError((_) => <OrgGroup>[]),
      ]);
      if (!mounted) return;
      final list = results[0] as List<Contact>;
      final groups = results[1] as List<OrgGroup>;
      setState(() {
        _contacts = list
            .where((c) => c.pid != widget.store.myPid)
            .toList();
        _orgGroups = groups;
        _contactsLoaded = true;
      });
      AppAvatar.precacheAll(context, _contacts.map((c) => c.avatarUrl));
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    } finally {
      if (mounted) setState(() => _loadingContacts = false);
    }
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
    _bgCheckTimer?.cancel();
    _messageSub?.cancel();
    _recallSub?.cancel();
    _readSub?.cancel();
    _dirSub?.cancel();
    _convSub?.cancel();
    _statusSub?.cancel();
    _openConvSub?.cancel();
    _updateSub?.cancel();
    _searchController.dispose();
    _contactSearchController.dispose();
    localStore.dispose();
    socket.dispose();
    super.dispose();
  }

  Future<void> _syncNativeAuth({bool clear = false}) async {
    if (!Platform.isAndroid) return;
    try {
      await ChatSocket.device.invokeMethod('syncNativeAuth', {
        'token': clear ? '' : widget.store.token,
        'baseUrl': widget.store.baseUrl,
        'myPid': clear ? '' : widget.store.myPid,
        'proxy': widget.store.proxy,
        'alerts': !clear && widget.store.alerts,
        'bgKeepalive': !clear && widget.store.bgKeepalive,
      });
    } catch (_) {}
  }

  Future<void> _refreshBgHealth() async {
    if (!Platform.isAndroid || !mounted) return;
    try {
      final status = await ChatSocket.device
          .invokeMapMethod<String, dynamic>('notificationStatus');
      if (!mounted || status == null) return;
      final frozen = status['bgFreezeDetected'] == true;
      final hint = (status['oemHint'] ?? '').toString().trim();
      setState(() {
        _bgFreezeDetected = frozen;
        if (!frozen) _freezeBannerDismissed = false;
        if (hint.isNotEmpty) _oemHint = hint;
      });
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      socket.ensureConnected();
      _load();
      if (Platform.isAndroid) {
        unawaited(_syncNativeAuth());
        unawaited(_refreshBgHealth());
        _bgCheckTimer?.cancel();
        _bgCheckTimer = Timer(
          const Duration(milliseconds: 1600),
          () => unawaited(_refreshBgHealth()),
        );
      }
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
      AppAvatar.precacheAll(
        context,
        items.expand((c) => [c.avatarUrl, ...c.members.map((m) => m.avatarUrl)]),
      );
      if (Platform.isAndroid) {
        unawaited(ChatSocket.device.invokeMethod('syncConversationsMeta', {
          'mutedIds': [for (final c in items) if (c.muted) c.id],
          'groupIds': [for (final c in items) if (c.type == 'group') c.id],
          'titles': {
            for (final c in items)
              if (c.displayName.isNotEmpty) c.id.toString(): c.displayName,
          },
          'unreadByConv': {for (final c in items) c.id.toString(): c.unread},
        }).catchError((_) {}));
      }
      unawaited(_warmLocalCache());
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

  Future<void> _warmLocalCache() async {
    if (_warmingLocalCache ||
        _leaving ||
        !mounted ||
        widget.createSocket != null ||
        _items.isEmpty) {
      return;
    }
    _warmingLocalCache = true;
    try {
      var fetched = 0;
      for (final c in List<Conversation>.from(_items)) {
        if (_leaving || !mounted || fetched >= 12) break;
        if (localStore.hasConversation(c.id)) continue;
        try {
          final page = await api.messages(c.id, size: 50);
          localStore.upsert(c.id, page.messages);
          fetched++;
        } catch (_) {}
      }
      if (mounted && _query.isNotEmpty) setState(() {});
    } finally {
      _warmingLocalCache = false;
    }
  }

  Future<void> _logout() async {
    if (_leaving) return;
    _leaving = true;
    await localStore.clearCurrent();
    if (Platform.isAndroid) {
      await _syncNativeAuth(clear: true);
      try {
        await ChatSocket.device.invokeMethod('notifications', false);
      } catch (_) {}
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
      builder: (ctx) => AppSheet(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '退出登录',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                '退出后需要重新输入账号密码，聊天记录不会丢失。',
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 13, height: 1.5, color: AppColors.slate500),
              ),
              const SizedBox(height: 22),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(ctx).pop(false),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.ink,
                        backgroundColor: AppColors.fill2,
                        minimumSize: const Size.fromHeight(48),
                      ),
                      child: const Text('取消'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      onPressed: () => Navigator.of(ctx).pop(true),
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.redFill,
                        foregroundColor: Colors.white,
                        minimumSize: const Size.fromHeight(48),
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

  Future<void> _open(Conversation conversation,
      {int? highlightMessageId}) async {
    FocusScope.of(context).unfocus();
    _openId = conversation.id;
    if (Platform.isAndroid) {
      unawaited(ChatSocket.device
          .invokeMethod('clearNotification', conversation.id)
          .catchError((_) {}));
      unawaited(ChatSocket.device
          .invokeMethod('setActiveConversation', conversation.id)
          .catchError((_) {}));
    }
    if (Platform.isIOS) {
      unawaited(ChatSocket.device
          .invokeMethod('setActiveConversation', conversation.id)
          .catchError((_) {}));
    }
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          api: api,
          socket: socket,
          store: widget.store,
          conversation: conversation,
          localStore: localStore,
          initialHighlightMessageId: highlightMessageId,
        ),
      ),
    );
    _openId = null;
    if (Platform.isAndroid) {
      unawaited(ChatSocket.device
          .invokeMethod('setActiveConversation', 0)
          .catchError((_) {}));
    }
    if (Platform.isIOS) {
      unawaited(ChatSocket.device
          .invokeMethod('setActiveConversation', null)
          .catchError((_) {}));
    }
    if (mounted) _load();
  }

  final GlobalKey _addMenuKey = GlobalKey();

  Future<void> _openAdminPanel() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => AdminScreen(api: api)),
    );
    if (mounted) {
      unawaited(_loadContacts());
      unawaited(_load());
    }
  }

  Future<void> _openQrScanner() async {
    if (!Platform.isAndroid) {
      showAppSnack(context, '当前平台暂不支持相机扫一扫');
      return;
    }
    try {
      final res = await ChatSocket.device
          .invokeMapMethod<String, dynamic>('scanQrCode');
      if (!mounted || res == null) return;
      final text = (res['text'] as String? ?? '').trim();
      if (text.isEmpty) return;
      await _handleQrScanned(text);
    } on PlatformException catch (e) {
      if (mounted) showAppSnack(context, e.message ?? '无法启动扫一扫');
    } catch (_) {
      if (mounted) showAppSnack(context, '扫一扫暂不可用');
    }
  }

  Future<void> _handleQrScanned(String rawText) async {
    final parsed = QrScanPayload.parse(rawText);
    if (parsed.kind == QrActionKind.group && parsed.groupId != null) {
      final match = _items.where((c) => c.id == parsed.groupId).firstOrNull;
      if (match != null) {
        await _open(match);
        return;
      }
      await showModalBottomSheet<void>(
        context: context,
        builder: (ctx) => AppSheet(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  '识别到企业群二维码',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 10),
                Text(
                  '群号：GRP-${parsed.groupId!.toString().padLeft(6, '0')}\n你当前暂未加入该群，请联系群主邀请入群。',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 13.5, height: 1.5, color: AppColors.slate600),
                ),
                const SizedBox(height: 18),
                FilledButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('知道了'),
                ),
              ],
            ),
          ),
        ),
      );
      return;
    }

    if (parsed.kind == QrActionKind.user && parsed.userKey != null) {
      if (!_contactsLoaded) await _loadContacts();
      final key = parsed.userKey!.toLowerCase();
      final matched = _contacts.where((c) {
        final cid = UserProfile(pid: c.pid, name: c.name)
            .displayChatId
            .toLowerCase();
        return c.pid.toLowerCase() == key || cid == key;
      }).firstOrNull;
      if (matched != null && mounted) {
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => FriendProfileScreen(
              api: api,
              socket: socket,
              pid: matched.pid,
              initialName: matched.name,
              initialAvatarUrl: matched.avatarUrl,
            ),
          ),
        );
        return;
      }
    }

    if (parsed.kind == QrActionKind.login) {
      await showModalBottomSheet<void>(
        context: context,
        builder: (ctx) => AppSheet(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(Icons.desktop_windows_rounded,
                    size: 40, color: AppColors.accentFill),
                const SizedBox(height: 10),
                Text(
                  'WenHeChat ${parsed.loginDevice ?? '桌面端'} 扫码登录',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 17, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                Text(
                  '已成功识别扫码登录协议二维码${(parsed.loginToken?.isNotEmpty ?? false) ? '（会话凭证：${parsed.loginToken!.substring(0, parsed.loginToken!.length > 10 ? 10 : parsed.loginToken!.length)}…）' : ''}。\n服务端扫码登录授权通道将在下一版本开放。',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 13, height: 1.55, color: AppColors.slate500),
                ),
                const SizedBox(height: 18),
                FilledButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('知道了'),
                ),
              ],
            ),
          ),
        ),
      );
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => AppSheet(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '扫码结果',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.fill2,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: SelectableText(
                  parsed.raw,
                  style: const TextStyle(
                      fontSize: 13.5, height: 1.5, color: AppColors.ink),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: const Text('关闭'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      onPressed: () async {
                        await Clipboard.setData(
                            ClipboardData(text: parsed.raw));
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        if (mounted) showAppSnack(context, '已复制扫码内容');
                      },
                      child: const Text('复制内容'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 微信风格右上角「+」深色悬浮菜单（发起群聊 / 发起单聊 / 扫一扫 / 管理面板，无收付款）
  Future<void> _showNewChatSheet() async {
    FocusScope.of(context).unfocus();
    final renderBox =
        _addMenuKey.currentContext?.findRenderObject() as RenderBox?;
    final topOffset = renderBox != null
        ? renderBox.localToGlobal(Offset(0, renderBox.size.height)).dy + 6
        : MediaQuery.paddingOf(context).top + 64;

    final action = await showGeneralDialog<String>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭菜单',
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 140),
      pageBuilder: (ctx, _, __) => Stack(
        children: [
          Positioned(
            top: topOffset,
            right: 12,
            child: Material(
              color: Colors.transparent,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 14),
                    child: CustomPaint(
                      size: const Size(14, 7),
                      painter: _PopoverArrowPainter(const Color(0xFF4C4C4C)),
                    ),
                  ),
                  Container(
                    width: 162,
                    decoration: BoxDecoration(
                      color: const Color(0xFF4C4C4C),
                      borderRadius: BorderRadius.circular(10),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x3D000000),
                          blurRadius: 18,
                          offset: Offset(0, 8),
                        ),
                      ],
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _wxPopoverItem(
                            ctx, Icons.chat_bubble_rounded, '发起群聊', 'group'),
                        const Divider(
                            height: 0.5,
                            thickness: 0.5,
                            indent: 46,
                            color: Color(0x1FFFFFFF)),
                        _wxPopoverItem(
                            ctx, Icons.person_add_alt_1_rounded, '发起单聊', 'single'),
                        const Divider(
                            height: 0.5,
                            thickness: 0.5,
                            indent: 46,
                            color: Color(0x1FFFFFFF)),
                        _wxPopoverItem(
                            ctx, Icons.qr_code_scanner_rounded, '扫一扫', 'scan'),
                        const Divider(
                            height: 0.5,
                            thickness: 0.5,
                            indent: 46,
                            color: Color(0x1FFFFFFF)),
                        _wxPopoverItem(ctx, Icons.admin_panel_settings_rounded,
                            '管理面板', 'admin'),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      transitionBuilder: (_, anim, __, child) => FadeTransition(
        opacity: anim,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.94, end: 1.0).animate(
            CurvedAnimation(parent: anim, curve: Curves.easeOutCubic),
          ),
          alignment: Alignment.topRight,
          child: child,
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'group') await _startGroup();
    if (action == 'single') await _startSingle();
    if (action == 'scan') await _openQrScanner();
    if (action == 'admin') await _openAdminPanel();
  }

  Widget _wxPopoverItem(
      BuildContext ctx, IconData icon, String label, String value) {
    return InkWell(
      onTap: () => Navigator.of(ctx).pop(value),
      splashColor: Colors.white12,
      highlightColor: Colors.white10,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13.5),
        child: Row(
          children: [
            Icon(icon, size: 20, color: Colors.white),
            const SizedBox(width: 13),
            Expanded(
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ),
      ),
    );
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

  Widget _ambientOrb(double size, Color color) => IgnorePointer(
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(
              colors: [color, color.withValues(alpha: 0)],
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final items = _filtered;
    final messageHits =
        _query.isEmpty ? const <LocalSearchHit>[] : localStore.search(_query, limit: 40);
    final convById = {for (final c in _items) c.id: c};
    final topPad = MediaQuery.paddingOf(context).top;
    final bottomPad = MediaQuery.paddingOf(context).bottom;
    final totalUnread =
        _items.fold<int>(0, (sum, c) => sum + (c.muted ? 0 : c.unread));
    final headerTitle = _tab == 0 ? '消息' : (_tab == 1 ? '通讯录' : '我');

    return PopScope(
      canPop: !Platform.isAndroid,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_tab != 0) {
          setState(() => _tab = 0);
        } else {
          unawaited(ChatSocket.device
              .invokeMethod('moveToBackground')
              .catchError((_) {}));
        }
      },
      child: Scaffold(
      backgroundColor: AppColors.bg,
      extendBodyBehindAppBar: true,
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(66),
        child: LiquidGlass(
          blur: 28,
          showBottomSeparator: true,
          child: SafeArea(
            bottom: false,
            child: SizedBox(
              height: 66,
              child: Padding(
                padding: const EdgeInsets.only(left: 20, right: 12),
                child: Row(
                  children: [
                    Text(
                      headerTitle,
                      style: const TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.6,
                        color: AppColors.ink,
                      ),
                    ),
                    const Spacer(),
                    if (_tab == 0) ...[
                      _buildStatus(),
                      const SizedBox(width: 6),
                      PopupMenuButton<String>(
                        tooltip: '更多选项',
                        onSelected: (action) async {
                          if (action == 'logout') return _confirmLogout();
                          await Navigator.of(context).push(MaterialPageRoute(
                            builder: (_) =>
                                SettingsScreen(api: api, socket: socket),
                          ));
                          if (mounted) {
                            _load();
                            unawaited(_loadMyProfile());
                            unawaited(_loadContacts());
                            unawaited(_syncNativeAuth());
                          }
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(
                              value: 'settings', child: Text('设置')),
                          PopupMenuItem(
                              value: 'logout',
                              child: Text('退出登录',
                                  style: TextStyle(color: AppColors.critText))),
                        ],
                        child: IgnorePointer(
                          child: GlassIconButton(
                            tooltip: '更多选项',
                            icon: Icons.more_horiz_rounded,
                            size: 38,
                            onPressed: () {},
                          ),
                        ),
                      ),
                      KeyedSubtree(
                        key: _addMenuKey,
                        child: GlassIconButton(
                          tooltip: '开始新对话',
                          icon: Icons.add_circle_outline_rounded,
                          size: 38,
                          onPressed: _showNewChatSheet,
                        ),
                      ),
                    ] else if (_tab == 1) ...[
                      GlassIconButton(
                        tooltip: '新建群聊',
                        icon: Icons.group_add_outlined,
                        size: 38,
                        onPressed: _startGroup,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
      body: Stack(
        children: [
          Positioned(
            top: -110,
            right: -70,
            child: _ambientOrb(280, const Color(0x20007AFF)),
          ),
          Positioned(
            bottom: -90,
            left: -70,
            child: _ambientOrb(260, const Color(0x165E5CE6)),
          ),
          if (_tab == 0)
            _loading
                ? Padding(
                    padding: EdgeInsets.only(top: topPad + 76),
                    child: const _ConversationSkeleton(),
                  )
                : RefreshIndicator(
                    edgeOffset: topPad + 70,
                    onRefresh: _load,
                    child: CustomScrollView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      slivers: [
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                                16, topPad + 78, 16, 12),
                            child: _buildSearchBar(),
                          ),
                        ),
                        if (Platform.isAndroid &&
                            widget.store.alerts &&
                            _bgFreezeDetected &&
                            !_freezeBannerDismissed)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(16, 0, 16, 12),
                              child: _buildBgFreezeBanner(),
                            ),
                          ),
                        if (items.isEmpty && messageHits.isEmpty)
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: _buildEmptySliverContent(),
                          )
                        else ...[
                          if (items.isNotEmpty) ...[
                            if (_query.isNotEmpty && messageHits.isNotEmpty)
                              const SliverToBoxAdapter(
                                child: Padding(
                                  padding: EdgeInsets.fromLTRB(22, 0, 22, 6),
                                  child: Text(
                                    '会话',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                      color: AppColors.slate500,
                                    ),
                                  ),
                                ),
                              ),
                            SliverPadding(
                              padding: EdgeInsets.fromLTRB(
                                  16,
                                  0,
                                  16,
                                  messageHits.isNotEmpty ? 14 : bottomPad + 98),
                              sliver: SliverToBoxAdapter(
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: AppColors.card,
                                    borderRadius: BorderRadius.circular(22),
                                    border: Border.all(
                                      color: AppColors.line2,
                                      width: 0.6,
                                    ),
                                    boxShadow: AppColors.softShadow,
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: Column(
                                    children: [
                                      for (var i = 0; i < items.length; i++) ...[
                                        if (i > 0)
                                          const Divider(
                                              indent: 78,
                                              height: 0.5,
                                              thickness: 0.5),
                                        _buildConversationTile(items[i]),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                          if (messageHits.isNotEmpty) ...[
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(22, 2, 22, 6),
                                child: Text(
                                  '本地聊天记录（${messageHits.length}）',
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.slate500,
                                  ),
                                ),
                              ),
                            ),
                            SliverPadding(
                              padding: EdgeInsets.fromLTRB(
                                  16, 0, 16, bottomPad + 98),
                              sliver: SliverToBoxAdapter(
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: AppColors.card,
                                    borderRadius: BorderRadius.circular(22),
                                    border: Border.all(
                                      color: AppColors.line2,
                                      width: 0.6,
                                    ),
                                    boxShadow: AppColors.softShadow,
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: Column(
                                    children: [
                                      for (var i = 0;
                                          i < messageHits.length;
                                          i++) ...[
                                        if (i > 0)
                                          const Divider(
                                              indent: 72,
                                              height: 0.5,
                                              thickness: 0.5),
                                        _buildSearchHitTile(
                                            messageHits[i], convById),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ],
                    ),
                  )
          else if (_tab == 1)
            _buildContactsTab(topPad, bottomPad)
          else
            _buildMeTab(topPad, bottomPad),
          Positioned(
            left: 24,
            right: 24,
            bottom: bottomPad + 12,
            child: _buildBottomTabBar(totalUnread),
          ),
        ],
      ),
    ),
    );
  }

  Widget _buildBottomTabBar(int totalUnread) {
    Widget tabItem(int index, IconData icon, IconData activeIcon, String label,
        {int badge = 0}) {
      final selected = _tab == index;
      return Expanded(
        child: SpringTap(
          onTap: () {
            if (_tab == index) return;
            setState(() => _tab = index);
            if (index == 1 && !_contactsLoaded) unawaited(_loadContacts());
            if (index == 2) unawaited(_loadMyProfile());
          },
          pressedScale: 0.92,
          haptic: true,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(
              color: selected
                  ? Colors.white.withValues(alpha: 0.88)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(24),
              boxShadow: selected ? AppColors.softShadow : null,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Icon(
                      selected ? activeIcon : icon,
                      size: 22,
                      color: selected ? AppColors.ink : AppColors.slate500,
                    ),
                    if (badge > 0)
                      Positioned(
                        top: -5,
                        right: -12,
                        child: Container(
                          constraints: const BoxConstraints(minWidth: 16),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 4, vertical: 1),
                          decoration: BoxDecoration(
                            color: AppColors.accentFill,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            badge > 99 ? '99+' : '$badge',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 9.5,
                              height: 1.25,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? AppColors.ink : AppColors.slate500,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: LiquidGlass(
          borderRadius: BorderRadius.circular(30),
          blur: 30,
          tint: const Color(0xC2FFFFFF),
          boxShadow: AppColors.dockShadow,
          padding: const EdgeInsets.all(4),
          child: Row(
            children: [
              tabItem(0, Icons.chat_bubble_outline_rounded,
                  Icons.chat_bubble_rounded, '消息',
                  badge: totalUnread),
              tabItem(1, Icons.contacts_outlined, Icons.contacts_rounded, '通讯录'),
              tabItem(2, Icons.person_outline_rounded, Icons.person_rounded, '我'),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildContactsTab(double topPad, double bottomPad) {
    final q = _contactQuery.toLowerCase();
    final filtered = _contacts.where((c) {
      if (q.isEmpty) return true;
      return [c.name, c.bio, c.region, c.groupName]
          .any((v) => v?.toLowerCase().contains(q) ?? false);
    }).toList();

    // 严格按管理员配置的扁平有序分组展示（非层级文件夹）
    final sections = <({String title, List<Contact> members})>[];
    final byGroupId = <int, List<Contact>>{};
    for (final g in _orgGroups) {
      byGroupId[g.id] = <Contact>[];
    }
    final extraGroups = <int, ({String name, List<Contact> members})>{};
    final unassigned = <Contact>[];
    for (final c in filtered) {
      final gid = c.groupId;
      if (gid != null && byGroupId.containsKey(gid)) {
        byGroupId[gid]!.add(c);
      } else if (gid != null && (c.groupName?.isNotEmpty ?? false)) {
        extraGroups
            .putIfAbsent(gid, () => (name: c.groupName!, members: <Contact>[]))
            .members
            .add(c);
      } else {
        unassigned.add(c);
      }
    }
    for (final g in _orgGroups) {
      final list = byGroupId[g.id]!;
      if (list.isNotEmpty) {
        sections.add((title: '${g.name} · ${list.length}', members: list));
      }
    }
    for (final extra in extraGroups.values) {
      if (extra.members.isNotEmpty) {
        sections.add((
          title: '${extra.name} · ${extra.members.length}',
          members: extra.members,
        ));
      }
    }
    if (unassigned.isNotEmpty) {
      final label = _orgGroups.isNotEmpty || extraGroups.isNotEmpty
          ? '未分组'
          : '全部联系人';
      sections.add((title: '$label · ${unassigned.length}', members: unassigned));
    }

    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide.none,
    );

    return RefreshIndicator(
      edgeOffset: topPad + 70,
      onRefresh: _loadContacts,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(16, topPad + 78, 16, bottomPad + 98),
        children: [
          TextField(
            controller: _contactSearchController,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: '搜索联系人、分组、签名或地区',
              fillColor: AppColors.fill2,
              border: border,
              enabledBorder: border,
              focusedBorder: border.copyWith(
                borderSide:
                    const BorderSide(color: AppColors.separator, width: 1.2),
              ),
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(vertical: 11),
              prefixIcon: const Icon(Icons.search_rounded,
                  size: 21, color: AppColors.slate500),
            ),
          ),
          const SizedBox(height: 12),
          if (q.isEmpty) ...[
            Container(
              decoration: BoxDecoration(
                color: AppColors.card,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: AppColors.line2, width: 0.6),
                boxShadow: AppColors.softShadow,
              ),
              child: SpringTap(
                onTap: _startGroup,
                pressedScale: 0.985,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  child: Row(
                    children: [
                      Container(
                        width: 42,
                        height: 42,
                        decoration: BoxDecoration(
                          color: AppColors.iconBadgeBg,
                          borderRadius: BorderRadius.circular(13),
                        ),
                        child: const Icon(Icons.groups_outlined,
                            size: 22, color: AppColors.iconBadgeFg),
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Text(
                          '新建群聊',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: AppColors.ink,
                          ),
                        ),
                      ),
                      const Icon(Icons.chevron_right_rounded,
                          size: 20, color: AppColors.label3),
                    ],
                  ),
                ),
              ),
            ),
            if (_items.any((c) => c.type == 'group' && c.savedToContacts)) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 16, 8, 6),
                child: Text(
                  '群聊 · ${_items.where((c) => c.type == 'group' && c.savedToContacts).length}',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.slate500,
                  ),
                ),
              ),
              Container(
                decoration: BoxDecoration(
                  color: AppColors.card,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: AppColors.line2, width: 0.6),
                  boxShadow: AppColors.softShadow,
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    for (final entry in _items
                        .where((c) => c.type == 'group' && c.savedToContacts)
                        .toList()
                        .asMap()
                        .entries) ...[
                      if (entry.key > 0)
                        const Divider(indent: 72, height: 0.5, thickness: 0.5),
                      SpringTap(
                        onTap: () => _open(entry.value),
                        pressedScale: 0.985,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 11),
                          child: Row(
                            children: [
                              AppAvatar(
                                name: entry.value.displayName,
                                imageUrl: entry.value.avatarUrl,
                                size: 46,
                                isGroup: true,
                                groupMembers: entry.value.members,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      entry.value.displayName.isEmpty
                                          ? '群聊'
                                          : entry.value.displayName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w600,
                                        color: AppColors.ink,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '${entry.value.members.length} 位成员',
                                      style: const TextStyle(
                                          fontSize: 12.5,
                                          color: AppColors.slate500),
                                    ),
                                  ],
                                ),
                              ),
                              const Icon(Icons.chevron_right_rounded,
                                  size: 19, color: AppColors.label3),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
          if (_loadingContacts && !_contactsLoaded)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 32),
              child: Center(
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.2),
                ),
              ),
            )
          else if (filtered.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 48),
              child: AppEmptyState(
                icon: Icons.people_outline_rounded,
                title: '暂无联系人',
                description: '稍后下拉刷新或更换搜索关键词试试。',
              ),
            )
          else
            for (final sec in sections) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 16, 8, 6),
                child: Text(
                  sec.title,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.slate500,
                  ),
                ),
              ),
              Container(
                decoration: BoxDecoration(
                  color: AppColors.card,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: AppColors.line2, width: 0.6),
                  boxShadow: AppColors.softShadow,
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    for (var i = 0; i < sec.members.length; i++) ...[
                      if (i > 0)
                        const Divider(
                            indent: 72, height: 0.5, thickness: 0.5),
                      _buildContactDirectoryRow(sec.members[i]),
                    ],
                  ],
                ),
              ),
            ],
        ],
      ),
    );
  }

  Widget _buildContactDirectoryRow(Contact c) {
    final subtitle = (c.bio?.trim().isNotEmpty ?? false)
        ? c.bio!.trim()
        : (c.region?.trim().isNotEmpty ?? false)
            ? c.region!.trim()
            : '点击查看资料';
    return SpringTap(
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => FriendProfileScreen(
            api: api,
            socket: socket,
            pid: c.pid,
            initialName: c.name,
            initialAvatarUrl: c.avatarUrl,
            initialBio: c.bio,
            initialGender: c.gender,
            initialRegion: c.region,
            initialGroupName: c.groupName,
            initialCreatedAt: c.createdAt,
            initialLastSeenAt: c.lastSeenAt,
          ),
        ),
      ),
      pressedScale: 0.985,
      pressedOpacity: 0.80,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(
          children: [
            AppAvatar(name: c.name, imageUrl: c.avatarUrl, size: 46),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    c.name.isEmpty ? '未命名用户' : c.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.slate500,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right_rounded,
                size: 19, color: AppColors.label3),
          ],
        ),
      ),
    );
  }

  Future<void> _openEditProfile() async {
    final updated = await Navigator.of(context).push<UserProfile>(
      MaterialPageRoute(
        builder: (_) => ProfileEditScreen(api: api, initial: _myProfile),
      ),
    );
    if (updated != null && mounted) {
      setState(() => _myProfile = updated);
    } else if (mounted) {
      unawaited(_loadMyProfile());
    }
  }

  Widget _meTile(IconData icon, String title, VoidCallback onTap,
      {bool destructive = false, String? trailingText}) {
    return SpringTap(
      onTap: onTap,
      pressedScale: 0.985,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: destructive ? AppColors.critBg : AppColors.iconBadgeBg,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(
                icon,
                size: 18,
                color: destructive ? AppColors.critText : AppColors.iconBadgeFg,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w500,
                  color: destructive ? AppColors.critText : AppColors.ink,
                ),
              ),
            ),
            if (trailingText != null) ...[
              Text(
                trailingText,
                style: const TextStyle(
                  fontSize: 13,
                  color: AppColors.slate500,
                ),
              ),
              const SizedBox(width: 4),
            ],
            const Icon(Icons.chevron_right_rounded,
                size: 20, color: AppColors.label3),
          ],
        ),
      ),
    );
  }

  Widget _buildMeTab(double topPad, double bottomPad) {
    final store = widget.store;
    final name = _myProfile?.name.isNotEmpty == true
        ? _myProfile!.name
        : (store.myName.isEmpty ? '未命名' : store.myName);
    final avatar = _myProfile?.avatarUrl ?? store.myAvatar;
    final bio = (_myProfile?.bio?.trim().isNotEmpty ?? false)
        ? _myProfile!.bio!.trim()
        : store.myBio.trim();
    final chatId = _myProfile?.displayChatId ??
        UserProfile(pid: store.myPid, name: name).displayChatId;

    return ListView(
      padding: EdgeInsets.fromLTRB(16, topPad + 78, 16, bottomPad + 98),
      children: [
        SpringTap(
          onTap: _openEditProfile,
          pressedScale: 0.985,
          child: Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: AppColors.card,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: AppColors.line2, width: 0.6),
              boxShadow: AppColors.softShadow,
            ),
            child: Row(
              children: [
                AppAvatar(name: name, imageUrl: avatar, size: 64),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.3,
                          color: AppColors.ink,
                        ),
                      ),
                      if (chatId.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          '聊天号：$chatId',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            color: AppColors.slate500,
                          ),
                        ),
                      ],
                      if (bio.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          bio,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            color: AppColors.ink2,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right_rounded,
                    size: 22, color: AppColors.label3),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Container(
          decoration: BoxDecoration(
            color: AppColors.card,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: AppColors.line2, width: 0.6),
            boxShadow: AppColors.softShadow,
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              _meTile(
                Icons.admin_panel_settings_outlined,
                '管理面板',
                _openAdminPanel,
                trailingText: '分组 · 员工 · 白名单',
              ),
              if (Platform.isAndroid) ...[
                const Divider(indent: 60, height: 0.5, thickness: 0.5),
                _meTile(
                  Icons.qr_code_scanner_rounded,
                  '扫一扫',
                  _openQrScanner,
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        Container(
          decoration: BoxDecoration(
            color: AppColors.card,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: AppColors.line2, width: 0.6),
            boxShadow: AppColors.softShadow,
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              _meTile(Icons.settings_outlined, '设置', () async {
                await Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => SettingsScreen(api: api, socket: socket),
                  ),
                );
                if (mounted) {
                  _load();
                  unawaited(_loadMyProfile());
                  unawaited(_syncNativeAuth());
                }
              }),
              const Divider(indent: 60, height: 0.5, thickness: 0.5),
              _meTile(
                Icons.system_update_outlined,
                '检查更新',
                () async {
                  try {
                    final info = await api.checkUpdate();
                    if (!mounted) return;
                    if (info.hasUpdate) {
                      _shownUpdateVersion = '';
                      _promptUpdate(info);
                    } else {
                      showAppSnack(context, '已是最新版本');
                    }
                  } catch (_) {
                    if (mounted) showAppSnack(context, '检查更新失败，请稍后重试');
                  }
                },
                trailingText: 'v${AppConfig.version}',
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Container(
          decoration: BoxDecoration(
            color: AppColors.card,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: AppColors.line2, width: 0.6),
            boxShadow: AppColors.softShadow,
          ),
          clipBehavior: Clip.antiAlias,
          child: _meTile(Icons.logout_rounded, '退出登录', _confirmLogout,
              destructive: true),
        ),
      ],
    );
  }

  Widget _buildBgFreezeBanner() {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: AppColors.warnBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: AppColors.warn.withValues(alpha: 0.35),
          width: 0.8,
        ),
      ),
      child: Row(
        children: [
          const Icon(Icons.bolt_rounded, size: 19, color: AppColors.warnText),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '系统在后台冻结了连接，切出后无法收消息',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.warnText,
                  ),
                ),
                if (_oemHint.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    _oemHint,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppColors.ink2,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 6),
          SpringTap(
            onTap: () => unawaited(ChatSocket.device
                .invokeMethod('openOemBackgroundSettings')
                .catchError((_) {})),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: AppColors.card,
                borderRadius: BorderRadius.circular(999),
              ),
              child: const Text(
                '去开启',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.accentText,
                ),
              ),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            icon: const Icon(Icons.close_rounded,
                size: 16, color: AppColors.slate500),
            tooltip: '关闭提示',
            onPressed: () => setState(() => _freezeBannerDismissed = true),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchBar() {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide.none,
    );
    return TextField(
      controller: _searchController,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: '搜索会话、成员或消息',
        fillColor: AppColors.fill2,
        border: border,
        enabledBorder: border,
        focusedBorder: border.copyWith(
          borderSide: const BorderSide(color: AppColors.accent, width: 1.4),
        ),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(vertical: 11),
        prefixIconConstraints:
            const BoxConstraints(minWidth: 42, minHeight: 42),
        prefixIcon: const Icon(Icons.search_rounded,
            size: 21, color: AppColors.slate500),
        suffixIconConstraints: const BoxConstraints(maxHeight: 42),
        suffixIcon: _searchController.text.isEmpty
            ? null
            : IconButton(
                icon: const Icon(Icons.cancel_rounded,
                    size: 19, color: AppColors.slate500),
                tooltip: '清空搜索',
                onPressed: _searchController.clear,
              ),
      ),
    );
  }

  Widget _buildStatus() {
    final label = _online
        ? '在线'
        : (_status == 'connecting' ? '连接中' : '重连中');
    return SpringTap(
      onTap: _online ? null : () => socket.ensureConnected(),
      pressedScale: 0.92,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: AppColors.fill2,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: _online ? AppColors.ok : AppColors.warn,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: AppColors.ink2,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptySliverContent() {
    if (_items.isNotEmpty) {
      return const Center(
        child: AppEmptyState(
          icon: Icons.search_off_rounded,
          title: '没有匹配的会话',
          description: '换个关键词试试，或清空搜索查看全部会话。',
        ),
      );
    }
    return Center(
      child: AppEmptyState(
        icon: Icons.chat_bubble_outline_rounded,
        title: '还没有会话',
        description: '发起单聊或新建群聊，和同事开始沟通。',
        action: Column(
          children: [
            SizedBox(
              width: 210,
              child: FilledButton.icon(
                onPressed: _startSingle,
                icon: const Icon(Icons.person_add_outlined, size: 18),
                label: const Text('发起单聊'),
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: 210,
              child: OutlinedButton.icon(
                onPressed: _startGroup,
                icon: const Icon(Icons.groups_outlined, size: 18),
                label: const Text('新建群聊'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchHitTile(
      LocalSearchHit hit, Map<int, Conversation> convById) {
    final conv = convById[hit.conversationId];
    final title = conv?.displayName.isNotEmpty == true
        ? conv!.displayName
        : hit.message.senderName;
    final prefix = conv?.type == 'group' && hit.message.senderName.isNotEmpty
        ? '${hit.message.senderName}: '
        : '';
    return SpringTap(
      onTap: conv == null
          ? null
          : () => _open(conv, highlightMessageId: hit.message.id),
      pressedScale: 0.985,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
        child: Row(
          children: [
            AppAvatar(
              name: title,
              imageUrl: conv?.avatarUrl ?? hit.message.senderAvatar,
              size: 44,
              isGroup: conv?.type == 'group',
              groupMembers: conv?.members,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: AppColors.ink,
                          ),
                        ),
                      ),
                      if (hit.message.createdAt != null) ...[
                        const SizedBox(width: 8),
                        Text(
                          Fmt.listTime(hit.message.createdAt!),
                          style: const TextStyle(
                              fontSize: 11.5, color: AppColors.slate500),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text.rich(
                    _highlightSpans('$prefix${hit.snippet}', hit.tokens),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 13, height: 1.35, color: AppColors.slate600),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  TextSpan _highlightSpans(String text, List<String> tokens) {
    if (tokens.isEmpty) return TextSpan(text: text);
    final lower = text.toLowerCase();
    final spans = <TextSpan>[];
    var pos = 0;
    while (pos < text.length) {
      var bestIdx = -1;
      var bestLen = 0;
      for (final tok in tokens) {
        final i = lower.indexOf(tok, pos);
        if (i >= 0 && (bestIdx < 0 || i < bestIdx)) {
          bestIdx = i;
          bestLen = tok.length;
        }
      }
      if (bestIdx < 0 || bestLen <= 0) {
        spans.add(TextSpan(text: text.substring(pos)));
        break;
      }
      if (bestIdx > pos) {
        spans.add(TextSpan(text: text.substring(pos, bestIdx)));
      }
      spans.add(TextSpan(
        text: text.substring(bestIdx, bestIdx + bestLen),
        style: const TextStyle(
          color: AppColors.accentText,
          fontWeight: FontWeight.w700,
        ),
      ));
      pos = bestIdx + bestLen;
    }
    return TextSpan(children: spans);
  }

  Widget _buildConversationTile(Conversation item) {
    final unread = item.unread;
    final preview = item.lastMessage?.trim() ?? '';
    return SpringTap(
      onTap: () => _open(item),
      pressedScale: 0.985,
      pressedOpacity: 0.80,
      child: Container(
        color: item.pinned ? const Color(0x0D007AFF) : Colors.transparent,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(
          children: [
            AppAvatar(
              name: item.displayName,
              imageUrl: item.avatarUrl,
              size: 50,
              isGroup: item.type == 'group',
              groupMembers: item.members,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                item.displayName.isEmpty
                                    ? '未命名会话'
                                    : item.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 16.5,
                                  letterSpacing: -0.25,
                                  fontWeight: unread > 0 && !item.muted
                                      ? FontWeight.w700
                                      : FontWeight.w600,
                                  color: AppColors.ink,
                                ),
                              ),
                            ),
                            if (item.pinned) ...[
                              const SizedBox(width: 4),
                              const Icon(Icons.push_pin_rounded,
                                  size: 13, color: AppColors.accentText),
                            ],
                            if (item.muted) ...[
                              const SizedBox(width: 4),
                              const Icon(Icons.notifications_off_outlined,
                                  size: 13.5, color: AppColors.label3),
                            ],
                          ],
                        ),
                      ),
                      if (item.lastMessageAt != null) ...[
                        const SizedBox(width: 8),
                        Text(Fmt.listTime(item.lastMessageAt!),
                            style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: AppColors.slate500)),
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
                            fontWeight:
                                unread > 0 ? FontWeight.w500 : FontWeight.w400,
                          ),
                        ),
                      ),
                      if (unread > 0) ...[
                        const SizedBox(width: 8),
                        if (item.muted)
                          Container(
                            width: 9,
                            height: 9,
                            decoration: const BoxDecoration(
                              color: AppColors.slate400,
                              shape: BoxShape.circle,
                            ),
                          )
                        else
                          Container(
                            constraints: const BoxConstraints(minWidth: 22),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              gradient: const LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [AppColors.accent, AppColors.accentFill],
                              ),
                              borderRadius: BorderRadius.circular(999),
                              boxShadow: const [
                                BoxShadow(
                                  color: Color(0x380071EC),
                                  blurRadius: 8,
                                  offset: Offset(0, 2),
                                ),
                              ],
                            ),
                            child: Text(
                              unread > 99 ? '99+' : '$unread',
                              semanticsLabel: '$unread 条未读消息',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                  fontSize: 12,
                                  height: 1.35,
                                  fontWeight: FontWeight.w700,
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

class _PopoverArrowPainter extends CustomPainter {
  final Color color;
  const _PopoverArrowPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(size.width / 2, 0)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _PopoverArrowPainter oldDelegate) =>
      oldDelegate.color != color;
}
