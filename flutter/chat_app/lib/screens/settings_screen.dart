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

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.api, required this.socket});
  final ApiClient api;
  final ChatSocket socket;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final proxy = TextEditingController(text: widget.api.store.proxy);
  late bool alerts = widget.api.store.alerts;
  final key = TextEditingController();
  final account = TextEditingController();
  bool busy = false;
  bool? restricted;
  List<Contact>? allowed;

  @override
  void dispose() {
    for (final field in [proxy, key, account]) {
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
            context, e is ApiException ? e.message : '操作失败，请检查网络或系统权限');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _toggleAlerts(bool enabled) async {
    setState(() => alerts = enabled);
    await run(() async {
      final api = widget.api;
      final store = api.store;
      await store.setAlerts(enabled);
      if (Platform.isAndroid || Platform.isIOS) {
        await ChatSocket.device.invokeMethod('notifications', enabled);
      }
      if (Platform.isIOS) {
        if (enabled) {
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
    });
  }

  Future<void> _saveProxy() async {
    final store = widget.api.store;
    final route = proxy.text.trim();
    if (!ApiClient.validProxy(route)) throw ApiException('代理格式应为 主机:端口');
    if (store.proxy != route) {
      await store.setProxy(route);
      await widget.socket.connect();
    }
    if (mounted) showAppSnack(context, '已保存');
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
      showAppSnack(context, '已是最新版本 v${AppConfig.version}');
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
              content: Text('确定移除「${item.name}」？'),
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

  Widget _iconBadge(IconData icon) => Container(
        width: 32,
        height: 32,
        decoration: BoxDecoration(
          color: AppColors.iconBadgeBg,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Icon(icon, size: 18, color: AppColors.iconBadgeFg),
      );

  Widget _card({required Widget child, EdgeInsets? padding}) {
    return Container(
      padding: padding ?? const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: AppColors.line2, width: 0.6),
        boxShadow: AppColors.softShadow,
      ),
      child: child,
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
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, topPad + 74, 16, 36),
        children: [
          if (busy)
            const Padding(
              padding: EdgeInsets.only(bottom: 10),
              child: ClipRRect(
                borderRadius: BorderRadius.all(Radius.circular(99)),
                child: LinearProgressIndicator(minHeight: 2.5),
              ),
            ),
          _card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (Platform.isAndroid || Platform.isIOS) ...[
                  Row(
                    children: [
                      _iconBadge(Icons.notifications_outlined),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Text(
                          '新消息通知',
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w500,
                            color: AppColors.ink,
                          ),
                        ),
                      ),
                      Switch.adaptive(
                        value: alerts,
                        onChanged: busy ? null : _toggleAlerts,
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
                  pressedScale: 0.98,
                  haptic: true,
                  child: Row(
                    children: [
                      _iconBadge(Icons.system_update_outlined),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Text(
                          '检查更新',
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w500,
                            color: AppColors.ink,
                          ),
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
          const SizedBox(height: 14),
          _card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    _iconBadge(Icons.dns_outlined),
                    const SizedBox(width: 12),
                    const Text(
                      '服务器',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w500,
                        color: AppColors.ink,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        widget.api.baseUrl,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: const TextStyle(
                          fontSize: 13.5,
                          color: AppColors.slate500,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: proxy,
                        autocorrect: false,
                        decoration: const InputDecoration(
                          labelText: 'HTTP 代理',
                          hintText: '主机:端口（留空直连）',
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(76, 46),
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                      ),
                      onPressed: busy ? null : () => run(_saveProxy),
                      child: const Text('保存'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          _card(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Theme(
              data: Theme.of(context)
                  .copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(top: 10, bottom: 10),
                title: const Text('授权管理',
                    style: TextStyle(
                        fontSize: 15.5, fontWeight: FontWeight.w500)),
                leading: _iconBadge(Icons.admin_panel_settings_outlined),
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
                      restricted == true ? '仅限白名单成员' : '当前开放注册用户',
                      style: const TextStyle(
                          fontSize: 12.5, color: AppColors.slate500),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: account,
                      decoration: InputDecoration(
                        labelText: '手机号或邮箱',
                        suffixIcon: IconButton(
                          icon: const Icon(Icons.person_add_alt_1_rounded),
                          tooltip: '添加成员',
                          onPressed: busy
                              ? null
                              : () => run(() async {
                                    await widget.api.authorize(
                                        key.text.trim(), account.text.trim());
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
    );
  }
}
