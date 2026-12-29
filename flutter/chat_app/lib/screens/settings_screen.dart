import 'dart:io';

import 'package:flutter/material.dart';

import '../api.dart';
import '../chat_socket.dart';
import '../config.dart';
import '../models.dart';
import '../theme.dart';
import '../utils/ui.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/update_dialog.dart';
import 'profile_edit_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.api, required this.socket});
  final ApiClient api;
  final ChatSocket socket;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final name = TextEditingController(text: widget.api.store.myName);
  late final proxy = TextEditingController(text: widget.api.store.proxy);
  late bool alerts = widget.api.store.alerts;
  final key = TextEditingController();
  final account = TextEditingController();
  bool busy = false;
  bool? restricted;
  List<Contact>? allowed;

  @override
  void dispose() {
    for (final field in [name, proxy, key, account]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } catch (e) {
      if (mounted) {
        showAppSnack(
            context, e is ApiException ? e.message : '设置未保存，请检查网络或系统权限');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> save() async {
    final api = widget.api;
    final store = api.store;
    final route = proxy.text.trim();
    if (!ApiClient.validProxy(route)) throw ApiException('代理格式应为 主机:端口');
    if (name.text.trim() != store.myName) await api.setName(name.text.trim());
    await store.setAlerts(alerts);
    if (Platform.isAndroid || Platform.isIOS) {
      await ChatSocket.device.invokeMethod('notifications', alerts);
    }
    if (Platform.isIOS) {
      if (alerts) {
        await widget.socket.syncCachedPushTokens(includeApns: true);
      } else {
        try {
          await api.unregisterPushDevice(
            tokenKind: 'apns',
            deviceToken: store.apnsToken.isEmpty ? null : store.apnsToken,
          );
        } catch (_) {}
      }
    }
    if (store.proxy != route) {
      await store.setProxy(route);
      await widget.socket.connect();
    }
    if (mounted) showAppSnack(context, '设置已保存');
  }

  Future<void> checkForUpdate() async {
    final info = await widget.api.checkUpdate();
    if (!mounted) return;
    if (info.hasUpdate) {
      await showUpdateDialog(
        context,
        info: info,
        socket: widget.socket,
        proxy: widget.api.store.proxy,
      );
    } else {
      showAppSnack(context, '当前已是最新版本 v${AppConfig.version}');
    }
  }

  Future<void> refresh() async {
    restricted = await widget.api.restricted();
    final items = await widget.api.whitelist(key.text.trim());
    if (mounted) setState(() => allowed = items);
  }

  Future<void> revoke(Contact item) async {
    final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
              title: const Text('移出白名单'),
              content: Text('确定移除「${item.name}」？仅白名单模式下会立即断开此账号。'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('取消')),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.redFill,
                    minimumSize: const Size(84, 42),
                  ),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('移除'),
                ),
              ],
            ));
    if (!mounted || ok != true) return;
    await widget.api.authorize(key.text.trim(), item.pid, remove: true);
    await refresh();
  }

  Widget _iconBadge(IconData icon, [Color? bg]) => Container(
        width: 32,
        height: 32,
        decoration: BoxDecoration(
          color: AppColors.iconBadgeBg,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Icon(icon, size: 18, color: AppColors.iconBadgeFg),
      );

  Widget _insetGroup({required String header, required Widget child}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
          child: Text(
            header,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: AppColors.slate500,
              letterSpacing: 0.2,
            ),
          ),
        ),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.card,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: AppColors.line2, width: 0.6),
            boxShadow: AppColors.softShadow,
          ),
          child: child,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final topPad = MediaQuery.paddingOf(context).top;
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
                      '设置',
                      style: TextStyle(
                        fontSize: 20,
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
            top: -80,
            right: -60,
            child: IgnorePointer(
              child: Container(
                width: 240,
                height: 240,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [Color(0x20007AFF), Color(0x00007AFF)],
                  ),
                ),
              ),
            ),
          ),
          ListView(
            padding: EdgeInsets.fromLTRB(16, topPad + 64, 16, 36),
            children: [
              if (busy)
                const Padding(
                  padding: EdgeInsets.only(bottom: 8),
                  child: ClipRRect(
                    borderRadius: BorderRadius.all(Radius.circular(99)),
                    child: LinearProgressIndicator(minHeight: 3),
                  ),
                ),
              _insetGroup(
                header: '账号与资料',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        _iconBadge(Icons.person_rounded, AppColors.accent),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.api.store.lastAccount.isEmpty
                                    ? '当前账号'
                                    : widget.api.store.lastAccount,
                                style: const TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.ink,
                                ),
                              ),
                              const SizedBox(height: 1),
                              const Text(
                                '与站点账号共用，昵称同步生效',
                                style: TextStyle(
                                    fontSize: 12, color: AppColors.slate500),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: name,
                      maxLength: 20,
                      decoration: const InputDecoration(
                        labelText: '网站昵称',
                        helperText: '修改后同步到网站和聊天，历史消息保留原昵称',
                      ),
                    ),
                    const SizedBox(height: 6),
                    SpringTap(
                      onTap: busy
                          ? null
                          : () async {
                              final updated = await Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) =>
                                      ProfileEditScreen(api: widget.api),
                                ),
                              );
                              if (updated != null && mounted) {
                                name.text = widget.api.store.myName;
                                setState(() {});
                              }
                            },
                      pressedScale: 0.97,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(
                          children: [
                            _iconBadge(Icons.badge_outlined),
                            const SizedBox(width: 12),
                            const Expanded(
                              child: Text(
                                '头像、个性签名与地区',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w500,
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
                  ],
                ),
              ),
              _insetGroup(
                header: '通知与版本',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (Platform.isAndroid || Platform.isIOS) ...[
                      Row(
                        children: [
                          _iconBadge(
                              Icons.notifications_rounded, AppColors.crit),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  '新消息通知',
                                  style: TextStyle(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w500,
                                    color: AppColors.ink,
                                  ),
                                ),
                                Text(
                                  Platform.isIOS
                                      ? 'APNs 系统推送，不显示正文'
                                      : '后台检查未读，不显示正文',
                                  style: const TextStyle(
                                      fontSize: 12, color: AppColors.slate500),
                                ),
                              ],
                            ),
                          ),
                          Switch.adaptive(
                            value: alerts,
                            onChanged:
                                busy ? null : (v) => setState(() => alerts = v),
                          ),
                        ],
                      ),
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Divider(indent: 44),
                      ),
                    ],
                    SpringTap(
                      onTap: busy ? null : () => run(checkForUpdate),
                      pressedScale: 0.97,
                      haptic: true,
                      child: Row(
                        children: [
                          _iconBadge(
                              Icons.system_update_rounded, AppColors.ok),
                          const SizedBox(width: 12),
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '检查更新',
                                  style: TextStyle(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w500,
                                    color: AppColors.ink,
                                  ),
                                ),
                                Text(
                                  '获取最新版本并校验安装',
                                  style: TextStyle(
                                      fontSize: 12, color: AppColors.slate500),
                                ),
                              ],
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: AppColors.fill2,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: const Text(
                              'v${AppConfig.version}',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: AppColors.ink2,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          const Icon(Icons.chevron_right_rounded,
                              size: 20, color: AppColors.label3),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              _insetGroup(
                header: '连接与代理',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        _iconBadge(Icons.dns_rounded, AppColors.slate600),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.api.baseUrl,
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.ink,
                                ),
                              ),
                              const Text(
                                '退出登录后可切换服务器',
                                style: TextStyle(
                                    fontSize: 12, color: AppColors.slate500),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: proxy,
                      autocorrect: false,
                      decoration: const InputDecoration(
                        labelText: 'HTTP 代理',
                        hintText: 'proxy.example.com:8080',
                        helperText: '留空直连，适用于消息、文件和通话信令',
                      ),
                    ),
                    const SizedBox(height: 16),
                    SpringTap(
                      onTap: busy ? null : () => run(save),
                      pressedScale: 0.96,
                      haptic: true,
                      child: Container(
                        height: 48,
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [AppColors.accent, AppColors.accentFill],
                          ),
                          borderRadius: BorderRadius.circular(14),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x360071EC),
                              blurRadius: 14,
                              offset: Offset(0, 5),
                            ),
                          ],
                        ),
                        alignment: Alignment.center,
                        child: const Text(
                          '保存设置',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              _insetGroup(
                header: '权限治理',
                child: Theme(
                  data: Theme.of(context)
                      .copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: const EdgeInsets.only(top: 10),
                    title: const Text('授权管理',
                        style: TextStyle(
                            fontSize: 15.5, fontWeight: FontWeight.w500)),
                    leading: _iconBadge(
                        Icons.admin_panel_settings_rounded, AppColors.warn),
                    onExpansionChanged: (open) {
                      if (!open) {
                        key.clear();
                        setState(() => allowed = null);
                      }
                    },
                    children: [
                      TextField(
                        controller: key,
                        obscureText: true,
                        enableSuggestions: false,
                        autocorrect: false,
                        onChanged: (_) => setState(() => allowed = null),
                        decoration: const InputDecoration(
                          labelText: '管理员令牌',
                          helperText: '仅用于本次管理，不在设备保存',
                        ),
                      ),
                      const SizedBox(height: 10),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                              minimumSize: const Size(124, 42)),
                          onPressed: busy ? null : () => run(refresh),
                          child: const Text('查看白名单'),
                        ),
                      ),
                      if (allowed != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          restricted == true
                              ? '仅限白名单成员登录'
                              : '当前所有注册用户均可登录，移出名单不会禁用账号。',
                          style: const TextStyle(
                              fontSize: 12.5, color: AppColors.slate500),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: account,
                          decoration: InputDecoration(
                            labelText: '网站手机号或邮箱',
                            suffixIcon: IconButton(
                              icon: const Icon(Icons.person_add_alt_1_rounded),
                              tooltip: '添加成员',
                              onPressed: busy
                                  ? null
                                  : () => run(() async {
                                        await widget.api.authorize(
                                            key.text.trim(),
                                            account.text.trim());
                                        if (!mounted) return;
                                        account.clear();
                                        await refresh();
                                      }),
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        for (final item in allowed!)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(item.name,
                                style: const TextStyle(
                                    fontSize: 15, fontWeight: FontWeight.w500)),
                            subtitle: Text(item.pid),
                            trailing: IconButton(
                              tooltip: '移出白名单',
                              icon: const Icon(Icons.person_remove_rounded,
                                  color: AppColors.critText),
                              onPressed:
                                  busy ? null : () => run(() => revoke(item)),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
