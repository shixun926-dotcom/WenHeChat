import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../chat_socket.dart';
import '../local_message_store.dart';
import '../models.dart';
import '../store.dart';
import '../theme.dart';
import '../utils/ui.dart';
import '../widgets/app_avatar.dart';
import '../widgets/liquid_glass.dart';
import 'friend_profile_screen.dart';

class GroupSettingsResult {
  final Conversation? conversation;
  final bool openSearch;
  final bool cleared;
  final bool left;

  const GroupSettingsResult({
    this.conversation,
    this.openSearch = false,
    this.cleared = false,
    this.left = false,
  });
}

/// 微信风格群聊 / 会话信息设置页。
class GroupSettingsScreen extends StatefulWidget {
  final ApiClient api;
  final ChatSocket socket;
  final AuthStore store;
  final Conversation initialConversation;
  final LocalMessageStore? localStore;

  const GroupSettingsScreen({
    super.key,
    required this.api,
    required this.socket,
    required this.store,
    required this.initialConversation,
    this.localStore,
  });

  @override
  State<GroupSettingsScreen> createState() => _GroupSettingsScreenState();
}

class _GroupSettingsScreenState extends State<GroupSettingsScreen> {
  final _memberSearch = TextEditingController();
  late Conversation _conv;
  String _memberQuery = '';
  bool _removeMode = false;
  bool _cleared = false;

  bool get _isGroup => _conv.type == 'group';
  bool get _isOwner => _conv.isOwner(widget.store.myPid);

  @override
  void initState() {
    super.initState();
    _conv = widget.initialConversation;
    _memberSearch.addListener(() {
      if (mounted) setState(() => _memberQuery = _memberSearch.text.trim().toLowerCase());
    });
    _refresh();
  }

  @override
  void dispose() {
    _memberSearch.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final fresh = await widget.api.conversationDetail(_conv.id);
      if (mounted) setState(() => _conv = fresh);
    } catch (_) {}
  }

  void _popResult({bool openSearch = false, bool left = false}) {
    Navigator.of(context).pop(GroupSettingsResult(
      conversation: left ? null : _conv,
      openSearch: openSearch,
      cleared: _cleared,
      left: left,
    ));
  }

  Future<void> _editTextDialog({
    required String title,
    required String initial,
    required String hint,
    required int maxLength,
    int maxLines = 1,
    required Future<Conversation> Function(String value) onSave,
  }) async {
    final ctrl = TextEditingController(text: initial);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: maxLength,
          maxLines: maxLines,
          decoration: InputDecoration(hintText: hint),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (result == null || !mounted) return;
    try {
      final updated = await onSave(result);
      if (mounted) {
        setState(() => _conv = updated);
        showAppSnack(context, '已保存');
      }
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    }
  }

  Future<void> _openAddMembers() async {
    List<Contact> contacts;
    try {
      contacts = await widget.api.contacts('');
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
      return;
    }
    if (!mounted) return;
    final existing = _conv.members.map((m) => m.pid).toSet();
    final available = contacts.where((c) => !existing.contains(c.pid)).toList();
    final picked = <String>{};
    var q = '';
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) {
          final filtered = available
              .where((c) => q.isEmpty ||
                  c.name.toLowerCase().contains(q) ||
                  (c.groupName ?? '').toLowerCase().contains(q))
              .toList();
          return AppSheet(
            heightFactor: 0.72,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                  child: Row(
                    children: [
                      const Text('添加群成员',
                          style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700)),
                      const Spacer(),
                      FilledButton(
                        onPressed: picked.isEmpty ? null : () => Navigator.pop(ctx, true),
                        child: Text(picked.isEmpty ? '确定' : '添加 (${picked.length})'),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: TextField(
                    decoration: const InputDecoration(
                      hintText: '搜索联系人姓名或分组',
                      prefixIcon: Icon(Icons.search_rounded, size: 19),
                      isDense: true,
                    ),
                    onChanged: (v) => setModal(() => q = v.trim().toLowerCase()),
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: filtered.isEmpty
                      ? const Center(child: Text('没有可添加的联系人', style: TextStyle(color: AppColors.slate500)))
                      : ListView.builder(
                          itemCount: filtered.length,
                          itemBuilder: (_, i) {
                            final c = filtered[i];
                            final checked = picked.contains(c.pid);
                            return CheckboxListTile(
                              value: checked,
                              onChanged: (v) => setModal(() {
                                if (v == true) {
                                  picked.add(c.pid);
                                } else {
                                  picked.remove(c.pid);
                                }
                              }),
                              secondary: AppAvatar(name: c.name, imageUrl: c.avatarUrl, size: 38),
                              title: Text(c.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                              subtitle: c.groupName != null ? Text(c.groupName!) : null,
                            );
                          },
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );
    if (ok != true || picked.isEmpty || !mounted) return;
    try {
      final updated = await widget.api.addGroupMembers(_conv.id, picked.toList());
      if (mounted) {
        setState(() => _conv = updated);
        showAppSnack(context, '已邀请 ${picked.length} 位成员加入群聊');
      }
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    }
  }

  Future<void> _removeMember(Member m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('移出群聊'),
        content: Text('确定将「${m.displayName}」移出群聊？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.crit),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('移出'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final updated = await widget.api.removeGroupMember(_conv.id, m.pid);
      if (mounted) {
        setState(() => _conv = updated);
        showAppSnack(context, '已将「${m.displayName}」移出群聊');
      }
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    }
  }

  void _showQrDialog() {
    final title = _conv.name ?? _conv.displayName;
    final code = 'GRP-${_conv.id.toString().padLeft(6, '0')}';
    final payload = 'wenhechat://group/${_conv.id}';
    final mat = _QrMatrix.encode(payload);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('群二维码'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                AppAvatar(
                  name: title,
                  imageUrl: _conv.avatarUrl,
                  size: 42,
                  isGroup: true,
                  groupMembers: _conv.members,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                      Text('${_conv.members.length} 位成员 · 企业群聊',
                          style: const TextStyle(fontSize: 12, color: AppColors.slate500)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.line2),
              ),
              child: CustomPaint(
                size: const Size(192, 192),
                painter: _QrPainter(mat),
              ),
            ),
            const SizedBox(height: 10),
            Text('群号：$code', style: const TextStyle(fontSize: 12.5, color: AppColors.slate500)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: 'WenHeChat 群聊「$title」（群号：$code）'));
              Navigator.pop(ctx);
              showAppSnack(context, '已复制群名片');
            },
            child: const Text('复制群名片'),
          ),
          FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('关闭')),
        ],
      ),
    );
  }

  Future<void> _updatePref({
    bool? muted,
    bool? pinned,
    bool? savedToContacts,
    bool? showMemberNicknames,
  }) async {
    try {
      final updated = await widget.api.updateConversationPreferences(
        _conv.id,
        muted: muted,
        pinned: pinned,
        savedToContacts: savedToContacts,
        showMemberNicknames: showMemberNicknames,
      );
      if (mounted) setState(() => _conv = updated);
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    }
  }

  Future<void> _clearHistory() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空聊天记录'),
        content: const Text('仅清除你自己的查看记录，不影响其他成员。确定清空？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.crit),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final updated = await widget.api.clearConversationHistory(_conv.id);
      widget.localStore?.clearConversation(_conv.id);
      if (mounted) {
        setState(() {
          _conv = updated;
          _cleared = true;
        });
        showAppSnack(context, '已清空聊天记录');
      }
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    }
  }

  Future<void> _leaveGroup() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出群聊'),
        content: Text(_isOwner
            ? '你是当前群主，退出后群主身份将自动移交给最早入群的成员。确定退出？'
            : '确定退出群聊「${_conv.name ?? _conv.displayName}」？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.crit),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('退出群聊'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await widget.api.leaveGroup(_conv.id);
      widget.localStore?.clearConversation(_conv.id);
      if (mounted) _popResult(left: true);
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final members = _conv.members.where((m) {
      if (_memberQuery.isEmpty) return true;
      return m.displayName.toLowerCase().contains(_memberQuery) ||
          m.name.toLowerCase().contains(_memberQuery);
    }).toList();

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _popResult();
      },
      child: Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
            onPressed: _popResult,
          ),
          title: Text(_isGroup ? '聊天信息 (${_conv.members.length})' : '聊天信息'),
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 36),
          children: [
            _card([
              if (_isGroup)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
                  child: TextField(
                    controller: _memberSearch,
                    style: const TextStyle(fontSize: 13.5),
                    decoration: InputDecoration(
                      hintText: '搜索群成员',
                      isDense: true,
                      filled: true,
                      fillColor: AppColors.fill2,
                      prefixIcon: const Icon(Icons.search_rounded, size: 18, color: AppColors.slate500),
                      contentPadding: const EdgeInsets.symmetric(vertical: 8),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.all(14),
                child: GridView(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 5,
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 6,
                    mainAxisExtent: 72,
                  ),
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  children: [
                    for (final m in members) _memberTile(m),
                    if (_isGroup && (!_conv.inviteConfirm || _isOwner))
                      _dashTile(Icons.add_rounded, '添加', _openAddMembers),
                    if (_isGroup && _isOwner && _conv.members.length > 1)
                      _dashTile(Icons.remove_rounded, _removeMode ? '完成' : '移出',
                          () => setState(() => _removeMode = !_removeMode),
                          active: _removeMode),
                  ],
                ),
              ),
            ]),
            if (_isGroup) ...[
              const SizedBox(height: 12),
              _card([
                _row('群聊名称', _conv.name ?? '未命名群聊', () {
                  _editTextDialog(
                    title: '修改群聊名称',
                    initial: _conv.name ?? '',
                    hint: '1–80 字',
                    maxLength: 80,
                    onSave: (v) => widget.api.updateGroup(_conv.id, name: v),
                  );
                }),
                const Divider(indent: 16, height: 0.5),
                _row('群公告',
                    (_conv.announcement?.isNotEmpty ?? false) ? _conv.announcement! : '发布后会通知全部群成员', () {
                  _editTextDialog(
                    title: '群公告',
                    initial: _conv.announcement ?? '',
                    hint: '发布后会通知全部群成员（留空清空）',
                    maxLength: 500,
                    maxLines: 4,
                    onSave: (v) => widget.api.updateGroup(_conv.id, announcement: v),
                  );
                }),
                const Divider(indent: 16, height: 0.5),
                _row('备注',
                    (_conv.remark?.isNotEmpty ?? false) ? _conv.remark! : '群聊的备注仅自己可见', () {
                  _editTextDialog(
                    title: '群聊备注',
                    initial: _conv.remark ?? '',
                    hint: '仅自己可见，留空恢复默认',
                    maxLength: 60,
                    onSave: (v) => widget.api.updateConversationPreferences(_conv.id, remark: v),
                  );
                }),
                const Divider(indent: 16, height: 0.5),
                _row('我在本群的昵称',
                    (_conv.myNicknameInGroup?.isNotEmpty ?? false)
                        ? _conv.myNicknameInGroup!
                        : widget.store.myName, () {
                  _editTextDialog(
                    title: '我在本群的昵称',
                    initial: _conv.myNicknameInGroup ?? '',
                    hint: '留空恢复个人昵称',
                    maxLength: 32,
                    onSave: (v) => widget.api.updateConversationPreferences(_conv.id, nicknameInGroup: v),
                  );
                }),
              ]),
            ],
            const SizedBox(height: 12),
            _card([
              if (_isGroup) ...[
                _actionRow('群二维码', Icons.qr_code_2_rounded, _showQrDialog),
                const Divider(indent: 16, height: 0.5),
              ],
              _actionRow('查找聊天内容', Icons.search_rounded, () => _popResult(openSearch: true)),
            ]),
            const SizedBox(height: 12),
            _card([
              if (_isGroup) ...[
                _switchRow('进群需要群主确认', _conv.inviteConfirm,
                    _isOwner
                        ? (v) async {
                            try {
                              final updated = await widget.api.updateGroup(_conv.id, inviteConfirm: v);
                              if (mounted) setState(() => _conv = updated);
                            } on ApiException catch (e) {
                              if (mounted) showAppSnack(context, e.message);
                            }
                          }
                        : null),
                const Divider(indent: 16, height: 0.5),
              ],
              _switchRow('消息免打扰', _conv.muted, (v) => _updatePref(muted: v)),
              const Divider(indent: 16, height: 0.5),
              _switchRow('置顶聊天', _conv.pinned, (v) => _updatePref(pinned: v)),
              if (_isGroup) ...[
                const Divider(indent: 16, height: 0.5),
                _switchRow('保存到通讯录', _conv.savedToContacts, (v) => _updatePref(savedToContacts: v)),
                const Divider(indent: 16, height: 0.5),
                _switchRow('显示群成员昵称', _conv.showMemberNicknames,
                    (v) => _updatePref(showMemberNicknames: v)),
              ],
            ]),
            const SizedBox(height: 14),
            _card([
              _dangerBtn('清空聊天记录', _clearHistory),
              if (_isGroup) ...[
                const Divider(height: 0.5),
                _dangerBtn('退出群聊', _leaveGroup),
              ],
            ]),
          ],
        ),
      ),
    );
  }

  Widget _card(List<Widget> children) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.line2, width: 0.6),
        boxShadow: AppColors.softShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(mainAxisSize: MainAxisSize.min, children: children),
    );
  }

  Widget _memberTile(Member m) {
    final canKick = _isGroup && _removeMode && _isOwner && m.pid != widget.store.myPid;
    return InkWell(
      onTap: canKick
          ? () => _removeMember(m)
          : () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => FriendProfileScreen(
                    api: widget.api,
                    socket: widget.socket,
                    pid: m.pid,
                    initialName: m.name,
                    initialAvatarUrl: m.avatarUrl,
                    fromChat: false,
                  ),
                ),
              ),
      borderRadius: BorderRadius.circular(10),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              AppAvatar(name: m.displayName, imageUrl: m.avatarUrl, size: 44),
              if (canKick)
                Positioned(
                  top: -4,
                  right: -4,
                  child: Container(
                    width: 18,
                    height: 18,
                    decoration: const BoxDecoration(color: AppColors.crit, shape: BoxShape.circle),
                    child: const Icon(Icons.remove, size: 12, color: Colors.white),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            m.displayName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11.5, color: AppColors.slate600),
          ),
        ],
      ),
    );
  }

  Widget _dashTile(IconData icon, String label, VoidCallback onTap, {bool active = false}) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: active ? AppColors.accentSoft : AppColors.fill2,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: active ? AppColors.accent : AppColors.separator),
            ),
            child: Icon(icon, size: 22, color: active ? AppColors.accentText : AppColors.slate500),
          ),
          const SizedBox(height: 4),
          Text(label, style: const TextStyle(fontSize: 11.5, color: AppColors.slate600)),
        ],
      ),
    );
  }

  Widget _row(String title, String value, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(
          children: [
            Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                value,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: const TextStyle(fontSize: 13.5, color: AppColors.slate500),
              ),
            ),
            const SizedBox(width: 4),
            const Icon(Icons.chevron_right_rounded, size: 19, color: AppColors.label3),
          ],
        ),
      ),
    );
  }

  Widget _actionRow(String title, IconData icon, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(
          children: [
            Expanded(child: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500))),
            Icon(icon, size: 19, color: AppColors.slate500),
            const SizedBox(width: 4),
            const Icon(Icons.chevron_right_rounded, size: 19, color: AppColors.label3),
          ],
        ),
      ),
    );
  }

  Widget _switchRow(String title, bool value, ValueChanged<bool>? onChanged) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Row(
        children: [
          Expanded(child: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500))),
          Switch.adaptive(value: value, onChanged: onChanged),
        ],
      ),
    );
  }

  Widget _dangerBtn(String title, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      child: SizedBox(
        width: double.infinity,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14),
          child: Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppColors.critText),
          ),
        ),
      ),
    );
  }
}

/// 轻量纯 Dart ISO/IEC 18004 Byte-mode QR 编码器（Version 1–5, ECC-L），无第三方依赖。
class _QrMatrix {
  static final Uint8List _exp = Uint8List(512);
  static final Uint8List _log = Uint8List(256);
  static bool _inited = false;

  static void _init() {
    if (_inited) return;
    _inited = true;
    var v = 1;
    for (var i = 0; i < 255; i++) {
      _exp[i] = v;
      _log[v] = i;
      v = (v << 1) ^ (v >= 128 ? 0x11d : 0);
    }
    for (var i = 255; i < 512; i++) {
      _exp[i] = _exp[i - 255];
    }
  }

  static int _mul(int a, int b) => (a != 0 && b != 0) ? _exp[_log[a] + _log[b]] : 0;

  static List<int> _rsPoly(int deg) {
    var p = [1];
    for (var i = 0; i < deg; i++) {
      final next = List<int>.filled(p.length + 1, 0);
      for (var j = 0; j < p.length; j++) {
        next[j] ^= p[j];
        next[j + 1] ^= _mul(p[j], _exp[i]);
      }
      p = next;
    }
    return p;
  }

  static List<int> _rsEc(List<int> data, int ecLen) {
    final gen = _rsPoly(ecLen);
    final res = List<int>.filled(ecLen, 0);
    for (final b in data) {
      final factor = b ^ res[0];
      for (var j = 0; j < ecLen - 1; j++) {
        res[j] = res[j + 1];
      }
      res[ecLen - 1] = 0;
      for (var j = 0; j < ecLen; j++) {
        res[j] ^= _mul(gen[j + 1], factor);
      }
    }
    return res;
  }

  static List<List<int>> encode(String text) {
    _init();
    final bytes = utf8.encode(text);
    const specs = [
      (1, 21, 19, 7, <int>[]),
      (2, 25, 34, 10, [6, 18]),
      (3, 29, 55, 15, [6, 22]),
      (4, 33, 80, 20, [6, 26]),
      (5, 37, 108, 26, [6, 30]),
    ];
    final spec = specs.firstWhere((s) => bytes.length + 2 <= s.$3, orElse: () => specs.last);
    final (ver, n, dataCap, ecLen, align) = spec;
    final payload = bytes.length > dataCap - 2 ? bytes.sublist(0, dataCap - 2) : bytes;
    final bits = <int>[];
    void push(int val, int len) {
      for (var i = len - 1; i >= 0; i--) {
        bits.add((val >> i) & 1);
      }
    }

    push(0x4, 4);
    push(payload.length, 8);
    for (final b in payload) {
      push(b, 8);
    }
    final term = (dataCap * 8 - bits.length).clamp(0, 4);
    push(0, term);
    while (bits.length % 8 != 0) {
      bits.add(0);
    }
    final data = <int>[];
    for (var i = 0; i < bits.length; i += 8) {
      var v = 0;
      for (var j = 0; j < 8; j++) {
        v = (v << 1) | bits[i + j];
      }
      data.add(v);
    }
    for (var pad = 0; data.length < dataCap; pad++) {
      data.add(pad.isEven ? 0xec : 0x11);
    }
    final code = [...data, ..._rsEc(data, ecLen)];
    final mat = List.generate(n, (_) => List<int>.filled(n, -1));
    final func = List.generate(n, (_) => List<bool>.filled(n, false));
    void setF(int r, int c, int v) {
      if (r >= 0 && c >= 0 && r < n && c < n) {
        mat[r][c] = v;
        func[r][c] = true;
      }
    }

    void finder(int r0, int c0) {
      for (var dr = -1; dr <= 7; dr++) {
        for (var dc = -1; dc <= 7; dc++) {
          final inside = dr >= 0 && dr <= 6 && dc >= 0 && dc <= 6;
          final on = inside &&
              (dr == 0 || dr == 6 || dc == 0 || dc == 6 || (dr >= 2 && dr <= 4 && dc >= 2 && dc <= 4));
          setF(r0 + dr, c0 + dc, on ? 1 : 0);
        }
      }
    }

    finder(0, 0);
    finder(0, n - 7);
    finder(n - 7, 0);
    for (var i = 8; i < n - 8; i++) {
      setF(6, i, i.isEven ? 1 : 0);
      setF(i, 6, i.isEven ? 1 : 0);
    }
    for (final r in align) {
      for (final c in align) {
        if (func[r][c]) continue;
        for (var dr = -2; dr <= 2; dr++) {
          for (var dc = -2; dc <= 2; dc++) {
            setF(r + dr, c + dc, (dr.abs() > 1 || dc.abs() > 1 || (dr == 0 && dc == 0)) ? 1 : 0);
          }
        }
      }
    }
    setF(4 * ver + 9, 8, 1);
    for (var i = 0; i < 9; i++) {
      if (!func[8][i]) setF(8, i, 0);
      if (!func[i][8]) setF(i, 8, 0);
    }
    for (var i = 0; i < 8; i++) {
      setF(8, n - 1 - i, 0);
      setF(n - 1 - i, 8, 0);
    }
    var bitIdx = 0;
    for (var col = n - 1; col >= 1; col -= 2) {
      if (col == 6) col--;
      final upward = (((n - 1 - col) >> 1) & 1) == 0;
      for (var step = 0; step < n; step++) {
        final r = upward ? n - 1 - step : step;
        for (final c in [col, col - 1]) {
          if (func[r][c]) continue;
          final b = bitIdx < code.length * 8 ? ((code[bitIdx >> 3] >> (7 - (bitIdx & 7))) & 1) : 0;
          bitIdx++;
          mat[r][c] = b ^ ((r + c).isEven ? 1 : 0);
        }
      }
    }
    const fmt = 0x77c4;
    int fBit(int i) => (fmt >> i) & 1;
    for (var i = 0; i <= 5; i++) {
      mat[8][i] = fBit(14 - i);
    }
    mat[8][7] = fBit(8);
    mat[8][8] = fBit(7);
    mat[7][8] = fBit(6);
    for (var i = 0; i <= 5; i++) {
      mat[5 - i][8] = fBit(5 - i);
    }
    for (var i = 0; i < 8; i++) {
      mat[8][n - 8 + i] = fBit(7 - i);
    }
    for (var i = 0; i < 7; i++) {
      mat[n - 1 - i][8] = fBit(14 - i);
    }
    return mat;
  }
}

class _QrPainter extends CustomPainter {
  final List<List<int>> mat;
  const _QrPainter(this.mat);

  @override
  void paint(Canvas canvas, Size size) {
    final n = mat.length;
    const quiet = 2;
    final cell = size.width / (n + quiet * 2);
    final paint = Paint()..color = const Color(0xFF111827);
    for (var r = 0; r < n; r++) {
      for (var c = 0; c < n; c++) {
        if (mat[r][c] == 1) {
          canvas.drawRect(
            Rect.fromLTWH((c + quiet) * cell, (r + quiet) * cell, cell + 0.3, cell + 0.3),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrPainter old) => old.mat != mat;
}
