import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../chat_socket.dart';
import '../models.dart';
import '../theme.dart';
import '../utils/format.dart';
import '../utils/ui.dart';
import '../widgets/app_avatar.dart';
import '../widgets/liquid_glass.dart';
import 'chat_screen.dart';
import 'image_preview_screen.dart';

/// 微信式好友资料页：Apple HIG / Liquid Glass 风格。
class FriendProfileScreen extends StatefulWidget {
  final ApiClient api;
  final ChatSocket socket;
  final String pid;
  final String initialName;
  final String? initialAvatarUrl;
  final String? initialBio;
  final String? initialGender;
  final String? initialRegion;
  final String? initialGroupName;
  final DateTime? initialCreatedAt;
  final DateTime? initialLastSeenAt;
  final bool fromChat;

  const FriendProfileScreen({
    super.key,
    required this.api,
    required this.socket,
    required this.pid,
    this.initialName = '',
    this.initialAvatarUrl,
    this.initialBio,
    this.initialGender,
    this.initialRegion,
    this.initialGroupName,
    this.initialCreatedAt,
    this.initialLastSeenAt,
    this.fromChat = false,
  });

  @override
  State<FriendProfileScreen> createState() => _FriendProfileScreenState();
}

class _FriendProfileScreenState extends State<FriendProfileScreen> {
  late UserProfile _profile;
  bool _loading = true;
  bool _busy = false;

  bool get _isSelf => widget.pid == widget.api.store.myPid;

  @override
  void initState() {
    super.initState();
    _profile = UserProfile(
      pid: widget.pid,
      name: widget.initialName,
      avatarUrl: widget.initialAvatarUrl,
      bio: widget.initialBio,
      gender: widget.initialGender,
      region: widget.initialRegion,
      groupName: widget.initialGroupName,
      createdAt: widget.initialCreatedAt,
      lastSeenAt: widget.initialLastSeenAt,
      self: _isSelf,
    );
    _fetch();
  }

  Future<void> _fetch() async {
    try {
      final fresh = await widget.api.userProfile(widget.pid);
      if (!mounted) return;
      setState(() {
        _profile = fresh;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _copyId() async {
    final id = _profile.displayChatId;
    if (id.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: id));
    if (mounted) showAppSnack(context, '已复制聊天号');
  }

  void _previewAvatar() {
    final raw = _profile.avatarUrl?.trim() ?? '';
    if (!raw.startsWith('http')) return;
    Navigator.of(context).push(
      PageRouteBuilder(
        pageBuilder: (_, __, ___) =>
            ImagePreviewScreen(url: raw, heroTag: 'avatar-${_profile.pid}'),
        transitionsBuilder: (_, animation, __, child) =>
            FadeTransition(opacity: animation, child: child),
        transitionDuration: const Duration(milliseconds: 180),
      ),
    );
  }

  Future<void> _openChat() async {
    if (_busy) return;
    if (widget.fromChat) {
      Navigator.of(context).maybePop();
      return;
    }
    setState(() => _busy = true);
    try {
      final conv = await widget.api.createSingle(_profile.pid);
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => ChatScreen(
            api: widget.api,
            socket: widget.socket,
            store: widget.api.store,
            conversation: conv,
          ),
        ),
      );
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _startCall(bool video) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final conv = await widget.api.createSingle(_profile.pid);
      await widget.socket.startCall(
        conv.id,
        _profile.name.isEmpty ? conv.displayName : _profile.name,
        video,
      );
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 78,
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 14.5,
                color: AppColors.slate500,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: const TextStyle(
                fontSize: 14.5,
                height: 1.4,
                color: AppColors.ink,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final topPad = MediaQuery.paddingOf(context).top;
    final name = _profile.name.isEmpty ? '未命名用户' : _profile.name;
    final bio = (_profile.bio?.trim().isNotEmpty ?? false)
        ? _profile.bio!.trim()
        : '未设置';
    final region = (_profile.region?.trim().isNotEmpty ?? false)
        ? _profile.region!.trim()
        : '未设置';
    final lastActive = _profile.lastSeenAt != null
        ? Fmt.listTime(_profile.lastSeenAt!)
        : '未知';
    final joined = _profile.createdAt != null
        ? '${_profile.createdAt!.year}年${_profile.createdAt!.month}月${_profile.createdAt!.day}日'
        : '未知';
    final online = widget.socket.lastStatus == 'connected';

    return Scaffold(
      backgroundColor: AppColors.bg,
      extendBodyBehindAppBar: true,
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(60),
        child: LiquidGlass(
          blur: 28,
          showBottomSeparator: true,
          child: SafeArea(
            bottom: false,
            child: SizedBox(
              height: 60,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  children: [
                    GlassIconButton(
                      tooltip:
                          MaterialLocalizations.of(context).backButtonTooltip,
                      icon: Icons.arrow_back_ios_new_rounded,
                      size: 38,
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      '个人资料',
                      style: TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.3,
                        color: AppColors.ink,
                      ),
                    ),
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
            top: -90,
            right: -60,
            child: IgnorePointer(
              child: Container(
                width: 240,
                height: 240,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [Color(0x1C007AFF), Color(0x00007AFF)],
                  ),
                ),
              ),
            ),
          ),
          ListView(
            padding: EdgeInsets.fromLTRB(16, topPad + 74, 16, 36),
            children: [
              Container(
                padding: const EdgeInsets.fromLTRB(20, 26, 20, 22),
                decoration: BoxDecoration(
                  color: AppColors.card,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: AppColors.line2, width: 0.6),
                  boxShadow: AppColors.softShadow,
                ),
                child: Column(
                  children: [
                    SpringTap(
                      onTap: (_profile.avatarUrl?.trim().isNotEmpty ?? false)
                          ? _previewAvatar
                          : null,
                      pressedScale: 0.94,
                      child: Hero(
                        tag: 'avatar-${_profile.pid}',
                        child: AppAvatar(
                          name: name,
                          imageUrl: _profile.avatarUrl,
                          size: 86,
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.4,
                              color: AppColors.ink,
                            ),
                          ),
                        ),
                        if (_profile.genderLabel.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: AppColors.fill2,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              _profile.genderLabel,
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: AppColors.slate600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (_profile.displayChatId.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      SpringTap(
                        onTap: _copyId,
                        pressedScale: 0.95,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: AppColors.fill3,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '聊天号：${_profile.displayChatId}',
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  color: AppColors.slate500,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                              const SizedBox(width: 5),
                              const Icon(
                                Icons.copy_rounded,
                                size: 13,
                                color: AppColors.iconMuted,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 16),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.only(bottom: 10),
                  child: ClipRRect(
                    borderRadius: BorderRadius.all(Radius.circular(99)),
                    child: LinearProgressIndicator(minHeight: 2.5),
                  ),
                ),
              Container(
                decoration: BoxDecoration(
                  color: AppColors.card,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: AppColors.line2, width: 0.6),
                  boxShadow: AppColors.softShadow,
                ),
                child: Column(
                  children: [
                    _infoRow(
                      '所属分组',
                      (_profile.groupName?.trim().isNotEmpty ?? false)
                          ? _profile.groupName!.trim()
                          : '未分组',
                    ),
                    const Divider(indent: 16, height: 0.5, thickness: 0.5),
                    _infoRow('个性签名', bio),
                    const Divider(indent: 16, height: 0.5, thickness: 0.5),
                    _infoRow('地区', region),
                    const Divider(indent: 16, height: 0.5, thickness: 0.5),
                    _infoRow('最近活跃', lastActive),
                    const Divider(indent: 16, height: 0.5, thickness: 0.5),
                    _infoRow('加入时间', joined),
                  ],
                ),
              ),
              if (!_isSelf) ...[
                const SizedBox(height: 22),
                Row(
                  children: [
                    Expanded(
                      child: SpringTap(
                        onTap: _busy ? null : _openChat,
                        pressedScale: 0.96,
                        haptic: true,
                        child: Container(
                          height: 50,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(16),
                            gradient: const LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [AppColors.accent, AppColors.accentFill],
                            ),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x380071EC),
                                blurRadius: 14,
                                offset: Offset(0, 5),
                              ),
                            ],
                          ),
                          alignment: Alignment.center,
                          child: _busy
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.chat_bubble_rounded,
                                        size: 18, color: Colors.white),
                                    SizedBox(width: 7),
                                    Text(
                                      '发消息',
                                      style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ],
                                ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    GlassIconButton(
                      tooltip: '语音通话',
                      icon: Icons.call_outlined,
                      size: 48,
                      onPressed: online && !_busy ? () => _startCall(false) : null,
                    ),
                    const SizedBox(width: 6),
                    GlassIconButton(
                      tooltip: '视频通话',
                      icon: Icons.videocam_outlined,
                      size: 48,
                      onPressed: online && !_busy ? () => _startCall(true) : null,
                    ),
                  ],
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
