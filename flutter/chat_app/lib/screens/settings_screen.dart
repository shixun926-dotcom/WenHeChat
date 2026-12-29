import 'dart:io';

import 'package:flutter/material.dart';

import '../api.dart';
import '../chat_socket.dart';
import '../config.dart';
import '../models.dart';
import '../theme.dart';
import '../utils/ui.dart';
import '../widgets/update_dialog.dart';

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
                OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.critText,
                      backgroundColor: AppColors.card,
                      minimumSize: const Size(84, 40),
                      side: const BorderSide(color: Color(0xFFF3D5D8)),
                    ),
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('移除')),
              ],
            ));
    if (!mounted || ok != true) return;
    await widget.api.authorize(key.text.trim(), item.pid, remove: true);
    await refresh();
  }

  Widget _sectionCard({required Widget child}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(19),
      ),
      child: child,
    );
  }

  Widget _sectionTitle(String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: AppColors.slate700,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('个人与系统设置'),
        centerTitle: true,
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1, thickness: 1, color: AppColors.line2),
        ),
      ),
      body: Column(
        children: [
          if (busy) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 28),
              children: [
                _sectionCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _sectionTitle('账号与资料'),
                      Row(
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: AppColors.tint,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Icon(Icons.person_outline,
                                size: 20, color: AppColors.primary),
                          ),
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
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.ink,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                const Text(
                                  '与站点账号共用，昵称同步生效',
                                  style: TextStyle(
                                      fontSize: 11.5,
                                      color: AppColors.slate500),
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
                          helperMaxLines: 3,
                          helperText: '修改后同步到网站和聊天，历史消息保留原昵称',
                        ),
                      ),
                    ],
                  ),
                ),
                _sectionCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _sectionTitle('通知与版本'),
                      if (Platform.isAndroid || Platform.isIOS) ...[
                        SwitchListTile.adaptive(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('新消息通知',
                              style: TextStyle(
                                  fontSize: 15, fontWeight: FontWeight.w500)),
                          subtitle: Text(Platform.isIOS
                              ? '通过 APNs 系统推送提醒，通知不显示正文'
                              : '后台定期检查未读消息，通知不显示正文'),
                          value: alerts,
                          onChanged:
                              busy ? null : (v) => setState(() => alerts = v),
                        ),
                        const Divider(height: 20),
                      ],
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: AppColors.tint,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(Icons.system_update_outlined,
                              size: 19, color: AppColors.primary),
                        ),
                        title: const Text('检查更新',
                            style: TextStyle(
                                fontSize: 15, fontWeight: FontWeight.w500)),
                        subtitle: const Text('获取最新客户端并校验安装'),
                        trailing: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 9, vertical: 4),
                          decoration: BoxDecoration(
                            color: AppColors.tint,
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: const Text(
                            'v${AppConfig.version}',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: AppColors.slate700,
                            ),
                          ),
                        ),
                        onTap: busy ? null : () => run(checkForUpdate),
                      ),
                    ],
                  ),
                ),
                _sectionCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _sectionTitle('连接与代理'),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: AppColors.tint,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(Icons.dns_outlined,
                              size: 19, color: AppColors.primary),
                        ),
                        title: Text(widget.api.baseUrl,
                            style: const TextStyle(
                                fontSize: 15, fontWeight: FontWeight.w500)),
                        subtitle: const Text('退出登录后可切换服务器'),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: proxy,
                        autocorrect: false,
                        decoration: const InputDecoration(
                          labelText: 'HTTP 代理',
                          hintText: 'proxy.example.com:8080',
                          helperMaxLines: 3,
                          helperText: '留空直连，适用于消息、文件和通话信令',
                        ),
                      ),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: busy ? null : () => run(save),
                        child: const Text('保存设置'),
                      ),
                    ],
                  ),
                ),
                _sectionCard(
                  child: Theme(
                    data: Theme.of(context)
                        .copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      childrenPadding: const EdgeInsets.only(top: 10),
                      title: const Text('授权管理',
                          style: TextStyle(
                              fontSize: 14, fontWeight: FontWeight.w600)),
                      leading: Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: AppColors.tint,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(Icons.admin_panel_settings_outlined,
                            size: 19, color: AppColors.primary),
                      ),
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
                            helperMaxLines: 3,
                            helperText: '仅用于本次管理，不在设备保存',
                          ),
                        ),
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                                minimumSize: const Size(120, 40)),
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
                                icon: const Icon(Icons.person_add_alt),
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
                                      fontSize: 14,
                                      fontWeight: FontWeight.w500)),
                              subtitle: Text(item.pid),
                              trailing: IconButton(
                                tooltip: '移出白名单',
                                icon: const Icon(Icons.person_remove_outlined,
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
          ),
        ],
      ),
    );
  }
}
