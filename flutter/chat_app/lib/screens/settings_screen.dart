import 'dart:io';

import 'package:flutter/material.dart';

import '../api.dart';
import '../chat_socket.dart';
import '../config.dart';
import '../models.dart';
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
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('移除')),
              ],
            ));
    if (!mounted || ok != true) return;
    await widget.api.authorize(key.text.trim(), item.pid, remove: true);
    await refresh();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('个人与系统设置')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        Text(widget.api.store.lastAccount,
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 18),
        TextField(
            controller: name,
            maxLength: 20,
            decoration: const InputDecoration(
                labelText: '网站昵称', helperText: '修改后同步到网站和聊天，历史消息保留原昵称')),
        if (Platform.isAndroid || Platform.isIOS)
          SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('新消息通知'),
              subtitle: Text(Platform.isIOS
                  ? '通过 APNs 系统推送提醒，通知不显示正文'
                  : '后台定期检查未读消息，通知不显示正文'),
              value: alerts,
              onChanged: busy ? null : (v) => setState(() => alerts = v)),
        const Divider(height: 34),
        ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.system_update_outlined),
            title: const Text('检查更新'),
            subtitle: const Text('当前版本 v${AppConfig.version}'),
            onTap: busy
                ? null
                : () => run(() async {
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
                    })),
        const Divider(height: 34),
        ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(widget.api.baseUrl),
            subtitle: const Text('退出登录后可切换服务器'),
            leading: const Icon(Icons.dns_outlined)),
        const SizedBox(height: 10),
        TextField(
            controller: proxy,
            autocorrect: false,
            decoration: const InputDecoration(
                labelText: 'HTTP 代理',
                hintText: 'proxy.example.com:8080',
                helperText: '留空直连，适用于消息、文件和通话信令')),
        const SizedBox(height: 16),
        FilledButton(
            onPressed: busy ? null : () => run(save),
            child: const Text('保存设置')),
        const SizedBox(height: 16),
        ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('授权管理'),
            leading: const Icon(Icons.admin_panel_settings_outlined),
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
                      labelText: '管理员令牌', helperText: '仅用于本次管理，不在设备保存')),
              TextButton(
                  onPressed: busy ? null : () => run(refresh),
                  child: const Text('查看白名单')),
              if (allowed != null) ...[
                Text(restricted == true
                    ? '仅限白名单成员登录'
                    : '当前所有注册用户均可登录，移出名单不会禁用账号。'),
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
                                          key.text.trim(), account.text.trim());
                                      if (!mounted) return;
                                      account.clear();
                                      await refresh();
                                    })))),
                for (final item in allowed!)
                  ListTile(
                      title: Text(item.name),
                      subtitle: Text(item.pid),
                      trailing: IconButton(
                          tooltip: '移出白名单',
                          icon: const Icon(Icons.person_remove_outlined),
                          onPressed:
                              busy ? null : () => run(() => revoke(item)))),
              ],
            ]),
        if (busy) const LinearProgressIndicator(),
      ]),
    );
  }
}
