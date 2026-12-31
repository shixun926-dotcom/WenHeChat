import 'package:flutter/material.dart';

import '../api.dart';
import '../models.dart';
import '../theme.dart';
import '../utils/ui.dart';
import '../widgets/app_avatar.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/sheet_parts.dart';

/// 企业管理员设置：由管理员令牌鉴权，支持有序通讯录分组管理、员工分组指派、账号注销与白名单准入。
class AdminScreen extends StatefulWidget {
  const AdminScreen({super.key, required this.api});

  final ApiClient api;

  @override
  State<AdminScreen> createState() => _AdminScreenState();
}

class _AdminScreenState extends State<AdminScreen> {
  final _tokenCtrl = TextEditingController();
  final _newGroupCtrl = TextEditingController();
  final _userSearchCtrl = TextEditingController();
  final _grantCtrl = TextEditingController();

  bool _unlocked = false;
  bool _busy = false;
  int _tab = 0; // 0: 通讯录分组, 1: 员工管理, 2: 白名单准入
  bool _restricted = false;
  List<OrgGroup> _groups = [];
  List<AdminUser> _users = [];
  List<Contact> _whitelist = [];

  String get _token => _tokenCtrl.text.trim();

  @override
  void dispose() {
    _tokenCtrl.dispose();
    _newGroupCtrl.dispose();
    _userSearchCtrl.dispose();
    _grantCtrl.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (e) {
      if (mounted) {
        showAppSnack(context, e is ApiException ? e.message : '操作失败，请稍后重试');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reloadAll() async {
    if (_token.isEmpty) throw ApiException('请输入管理员令牌');
    final results = await Future.wait<dynamic>([
      widget.api.adminOrgGroups(_token),
      widget.api.adminUsers(_token, q: _userSearchCtrl.text),
      widget.api.whitelist(_token),
      widget.api.restricted().catchError((_) => false),
    ]);
    if (!mounted) return;
    setState(() {
      _unlocked = true;
      _groups = results[0] as List<OrgGroup>;
      _users = results[1] as List<AdminUser>;
      _whitelist = results[2] as List<Contact>;
      _restricted = results[3] as bool;
    });
  }

  Future<void> _createGroup() async {
    final name = _newGroupCtrl.text.trim();
    if (name.isEmpty) throw ApiException('请输入分组名称');
    await widget.api.adminCreateOrgGroup(_token, name);
    _newGroupCtrl.clear();
    await _reloadAll();
    if (mounted) showAppSnack(context, '分组已创建');
  }

  Future<void> _moveGroup(int index, int delta) async {
    final next = index + delta;
    if (next < 0 || next >= _groups.length) return;
    final ids = _groups.map((g) => g.id).toList();
    final tmp = ids[index];
    ids[index] = ids[next];
    ids[next] = tmp;
    await widget.api.adminReorderOrgGroups(_token, ids);
    await _reloadAll();
  }

  Future<void> _renameGroup(OrgGroup group) async {
    final ctrl = TextEditingController(text: group.name);
    final nextName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重命名分组'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 40,
          decoration: const InputDecoration(hintText: '输入新分组名称'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(84, 42)),
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (!mounted ||
        nextName == null ||
        nextName.isEmpty ||
        nextName == group.name) {
      return;
    }
    await _run(() async {
      await widget.api.adminRenameOrgGroup(_token, group.id, nextName);
      await _reloadAll();
      if (mounted) showAppSnack(context, '分组已重命名');
    });
  }

  Future<void> _deleteGroup(OrgGroup group) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除分组'),
        content: Text('确定删除分组「${group.name}」？\n组内成员将自动移回「未分组」，不会注销员工账号。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.redFill,
              minimumSize: const Size(84, 42),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (!mounted || ok != true) return;
    await _run(() async {
      await widget.api.adminDeleteOrgGroup(_token, group.id);
      await _reloadAll();
      if (mounted) showAppSnack(context, '已删除分组');
    });
  }

  Future<void> _pickUserGroup(AdminUser emp) async {
    final sentinel = -1;
    final picked = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => AppSheet(
        child: ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.65),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SheetHandle(),
              const SizedBox(height: 12),
              Text(
                '设置「${emp.name}」的所属分组',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 16.5,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
              const SizedBox(height: 10),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    ListTile(
                      title: const Text('未分组'),
                      trailing: emp.groupId == null
                          ? const Icon(Icons.check_rounded,
                              color: AppColors.accentFill)
                          : null,
                      onTap: () => Navigator.pop(ctx, sentinel),
                    ),
                    for (final g in _groups)
                      ListTile(
                        title: Text(g.name),
                        subtitle: Text('${g.memberCount} 位成员',
                            style: const TextStyle(
                                fontSize: 12, color: AppColors.slate500)),
                        trailing: emp.groupId == g.id
                            ? const Icon(Icons.check_rounded,
                                color: AppColors.accentFill)
                            : null,
                        onTap: () => Navigator.pop(ctx, g.id),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || picked == null) return;
    final targetGroupId = picked == sentinel ? null : picked;
    if (targetGroupId == emp.groupId) return;
    await _run(() async {
      await widget.api.adminAssignUserGroup(_token, emp.pid, targetGroupId);
      await _reloadAll();
      if (mounted) showAppSnack(context, '已更新「${emp.name}」的所属分组');
    });
  }

  Future<void> _deactivateUser(AdminUser emp) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('注销员工账号'),
        content: Text(
          '确定永久注销「${emp.name}（${emp.chatId.isEmpty ? emp.pid : emp.chatId}）」？\n\n注销后将立即踢下线、清除全部登录凭证并从通讯录移除，不可恢复。',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.redFill,
              minimumSize: const Size(92, 42),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认注销'),
          ),
        ],
      ),
    );
    if (!mounted || ok != true) return;
    await _run(() async {
      await widget.api.adminDeactivateUser(_token, emp.pid);
      await _reloadAll();
      if (mounted) showAppSnack(context, '已注销员工「${emp.name}」');
    });
  }

  Future<void> _revokeWhitelist(Contact item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('移出白名单'),
        content: Text('确定移除「${item.name}」？'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.redFill,
              minimumSize: const Size(84, 42),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (!mounted || ok != true) return;
    await _run(() async {
      await widget.api.authorize(_token, item.pid, remove: true);
      await _reloadAll();
    });
  }

  void _lockPanel() {
    setState(() {
      _unlocked = false;
      _tokenCtrl.clear();
      _groups = [];
      _users = [];
      _whitelist = [];
      _tab = 0;
    });
    showAppSnack(context, '已锁定管理面板并清除令牌');
  }

  Widget _buildStatsRow() {
    Widget stat(String label, int count, IconData icon) {
      return Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          decoration: BoxDecoration(
            color: AppColors.card,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: AppColors.line2, width: 0.6),
            boxShadow: AppColors.softShadow,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 15, color: AppColors.accentFill),
                  const SizedBox(width: 5),
                  Text(label,
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.slate500)),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '$count',
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Row(
      children: [
        stat('分组', _groups.length, Icons.folder_copy_outlined),
        const SizedBox(width: 8),
        stat('员工', _users.length, Icons.badge_outlined),
        const SizedBox(width: 8),
        stat('白名单', _whitelist.length, Icons.verified_user_outlined),
      ],
    );
  }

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

  Widget _buildSegBar() {
    Widget tabBtn(int idx, String label) {
      final active = _tab == idx;
      return Expanded(
        child: GestureDetector(
          onTap: () => setState(() => _tab = idx),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsets.symmetric(vertical: 9),
            decoration: BoxDecoration(
              color: active ? AppColors.card : Colors.transparent,
              borderRadius: BorderRadius.circular(999),
              boxShadow: active ? AppColors.softShadow : null,
            ),
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                color: active ? AppColors.ink : AppColors.slate500,
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.fill2,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        children: [
          tabBtn(0, '通讯录分组'),
          tabBtn(1, '员工管理'),
          tabBtn(2, '白名单'),
        ],
      ),
    );
  }

  Widget _buildGroupsTab() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _newGroupCtrl,
                      maxLength: 40,
                      decoration: const InputDecoration(
                        labelText: '新分组名称',
                        hintText: '例如：研发部',
                        counterText: '',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(84, 46),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                    ),
                    onPressed: _busy ? null : () => _run(_createGroup),
                    child: const Text('添加'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      '通讯录严格按以下顺序平铺展示，支持按首字母排序或上下微调。',
                      style: TextStyle(fontSize: 12, color: AppColors.slate500),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 34),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: _busy || _groups.isEmpty
                        ? null
                        : () => _run(() async {
                              await widget.api
                                  .adminSortOrgGroupsByInitial(_token);
                              await _reloadAll();
                              if (mounted) showAppSnack(context, '已按首字母排序');
                            }),
                    child: const Text('按首字母排序', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (_groups.isEmpty)
          _card(
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Text(
                '暂未创建企业分组',
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.slate500),
              ),
            ),
          )
        else
          _card(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              children: [
                for (var i = 0; i < _groups.length; i++) ...[
                  if (i > 0)
                    const Divider(indent: 16, height: 0.5, thickness: 0.5),
                  Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    child: Row(
                      children: [
                        Container(
                          width: 26,
                          height: 26,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: AppColors.fill2,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            '${i + 1}',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: AppColors.slate600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _groups[i].name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.ink,
                                ),
                              ),
                              Text(
                                '${_groups[i].memberCount} 位成员',
                                style: const TextStyle(
                                    fontSize: 12, color: AppColors.slate500),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: '上移',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.arrow_upward_rounded, size: 19),
                          onPressed: _busy || i == 0
                              ? null
                              : () => _run(() => _moveGroup(i, -1)),
                        ),
                        IconButton(
                          tooltip: '下移',
                          visualDensity: VisualDensity.compact,
                          icon:
                              const Icon(Icons.arrow_downward_rounded, size: 19),
                          onPressed: _busy || i == _groups.length - 1
                              ? null
                              : () => _run(() => _moveGroup(i, 1)),
                        ),
                        IconButton(
                          tooltip: '重命名',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.edit_outlined, size: 19),
                          onPressed:
                              _busy ? null : () => _renameGroup(_groups[i]),
                        ),
                        IconButton(
                          tooltip: '删除分组',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.delete_outline_rounded,
                              size: 19, color: AppColors.critText),
                          onPressed:
                              _busy ? null : () => _deleteGroup(_groups[i]),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildUsersTab() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _card(
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _userSearchCtrl,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _run(_reloadAll),
                  decoration: const InputDecoration(
                    hintText: '搜索员工姓名、聊天号或分组',
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                    minimumSize: const Size(64, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 12)),
                onPressed: _busy ? null : () => _run(_reloadAll),
                child: const Text('搜索'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (_users.isEmpty)
          _card(
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Text(
                '未找到匹配的员工',
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.slate500),
              ),
            ),
          )
        else
          _card(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              children: [
                for (var i = 0; i < _users.length; i++) ...[
                  if (i > 0)
                    const Divider(indent: 68, height: 0.5, thickness: 0.5),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 10),
                    child: Row(
                      children: [
                        AppAvatar(
                          name: _users[i].name,
                          imageUrl: _users[i].avatarUrl,
                          size: 40,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _users[i].name.isEmpty
                                    ? '未命名'
                                    : _users[i].name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.ink,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                [
                                  if (_users[i].chatId.isNotEmpty)
                                    _users[i].chatId,
                                  if ((_users[i].accountHint ?? '').isNotEmpty)
                                    _users[i].accountHint!,
                                ].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 12, color: AppColors.slate500),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: _busy
                              ? null
                              : () => _pickUserGroup(_users[i]),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(
                              color: _users[i].groupName != null
                                  ? AppColors.accentSoft
                                  : AppColors.fill2,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ConstrainedBox(
                                  constraints:
                                      const BoxConstraints(maxWidth: 84),
                                  child: Text(
                                    _users[i].groupName ?? '未分组',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: _users[i].groupName != null
                                          ? AppColors.accentText
                                          : AppColors.slate600,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 2),
                                const Icon(Icons.keyboard_arrow_down_rounded,
                                    size: 16, color: AppColors.slate500),
                              ],
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '注销用户',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.person_off_outlined,
                              size: 20, color: AppColors.critText),
                          onPressed: _busy
                              ? null
                              : () => _deactivateUser(_users[i]),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildWhitelistTab() {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _restricted
                ? '当前模式：仅白名单成员可登录，移除后立即踢下线。'
                : '当前模式：开放全站注册用户互通聊天。',
            style: const TextStyle(fontSize: 12.5, color: AppColors.slate500),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _grantCtrl,
                  decoration: const InputDecoration(
                    labelText: '手机号或邮箱',
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                style: FilledButton.styleFrom(
                    minimumSize: const Size(74, 46),
                    padding: const EdgeInsets.symmetric(horizontal: 14)),
                onPressed: _busy
                    ? null
                    : () => _run(() async {
                          final acc = _grantCtrl.text.trim();
                          if (acc.isEmpty) throw ApiException('请输入手机号或邮箱');
                          await widget.api.authorize(_token, acc);
                          _grantCtrl.clear();
                          await _reloadAll();
                        }),
                child: const Text('授权'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (_whitelist.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Text('当前白名单为空',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.slate500)),
            )
          else
            for (final item in _whitelist)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(item.name,
                    style: const TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w500)),
                subtitle: Text(item.pid,
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.slate500)),
                trailing: IconButton(
                  tooltip: '移出白名单',
                  icon: const Icon(Icons.person_remove_rounded,
                      color: AppColors.critText),
                  onPressed: _busy ? null : () => _revokeWhitelist(item),
                ),
              ),
        ],
      ),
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
                    const Expanded(
                      child: Text(
                        '管理面板',
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.3,
                          color: AppColors.ink,
                        ),
                      ),
                    ),
                    if (_unlocked) ...[
                      GlassIconButton(
                        tooltip: '刷新数据',
                        icon: Icons.refresh_rounded,
                        size: 36,
                        onPressed: _busy ? null : () => _run(_reloadAll),
                      ),
                      const SizedBox(width: 6),
                      GlassIconButton(
                        tooltip: '锁定退出',
                        icon: Icons.lock_outline_rounded,
                        size: 36,
                        onPressed: _busy ? null : _lockPanel,
                      ),
                    ],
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
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(bottom: 10),
              child: ClipRRect(
                borderRadius: BorderRadius.all(Radius.circular(99)),
                child: LinearProgressIndicator(minHeight: 2.5),
              ),
            ),
          if (!_unlocked)
            _card(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    '验证企业管理员令牌',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    '通过验证后可管理通讯录有序分组、指派员工分组、注销员工账号及维护白名单。令牌仅在当前页面内存中使用，退出即销毁。',
                    style: TextStyle(
                        fontSize: 12.5,
                        height: 1.45,
                        color: AppColors.slate500),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _tokenCtrl,
                    obscureText: true,
                    enableSuggestions: false,
                    autocorrect: false,
                    onSubmitted: (_) => _run(_reloadAll),
                    decoration: const InputDecoration(
                      labelText: '管理员令牌',
                      hintText: '输入企业管理员令牌',
                    ),
                  ),
                  const SizedBox(height: 14),
                  FilledButton(
                    onPressed: _busy ? null : () => _run(_reloadAll),
                    child: const Text('验证并进入管理'),
                  ),
                ],
              ),
            )
          else ...[
            _buildStatsRow(),
            const SizedBox(height: 12),
            _buildSegBar(),
            const SizedBox(height: 14),
            if (_tab == 0)
              _buildGroupsTab()
            else if (_tab == 1)
              _buildUsersTab()
            else
              _buildWhitelistTab(),
          ],
        ],
      ),
    );
  }
}
