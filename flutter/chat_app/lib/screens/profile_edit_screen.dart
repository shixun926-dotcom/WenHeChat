import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../api.dart';
import '../models.dart';
import '../theme.dart';
import '../utils/ui.dart';
import '../widgets/app_avatar.dart';
import '../widgets/liquid_glass.dart';

/// 个人资料编辑页：支持更换压缩头像、昵称、个性签名、性别与地区。
class ProfileEditScreen extends StatefulWidget {
  final ApiClient api;
  final UserProfile? initial;

  const ProfileEditScreen({super.key, required this.api, this.initial});

  @override
  State<ProfileEditScreen> createState() => _ProfileEditScreenState();
}

class _ProfileEditScreenState extends State<ProfileEditScreen> {
  late final TextEditingController _name;
  late final TextEditingController _bio;
  late final TextEditingController _region;
  late String _avatarUrl;
  late String _gender;
  String _chatId = '';
  String _accountHint = '';
  bool _busy = false;
  bool _uploadingAvatar = false;

  @override
  void initState() {
    super.initState();
    final store = widget.api.store;
    final p = widget.initial;
    _name = TextEditingController(text: p?.name ?? store.myName);
    _bio = TextEditingController(text: p?.bio ?? store.myBio);
    _region = TextEditingController(text: p?.region ?? store.myRegion);
    _avatarUrl = p?.avatarUrl ?? store.myAvatar;
    _gender = p?.gender ?? store.myGender;
    _chatId = p?.displayChatId ??
        UserProfile(pid: store.myPid, name: store.myName).displayChatId;
    _accountHint = p?.accountHint ?? '';
    _loadLatest();
  }

  @override
  void dispose() {
    _name.dispose();
    _bio.dispose();
    _region.dispose();
    super.dispose();
  }

  Future<void> _loadLatest() async {
    try {
      final fresh = await widget.api.myProfile();
      if (!mounted) return;
      setState(() {
        if (_name.text.trim().isEmpty ||
            _name.text == widget.api.store.myName) {
          _name.text = fresh.name;
        }
        _bio.text = fresh.bio ?? '';
        _region.text = fresh.region ?? '';
        _avatarUrl = fresh.avatarUrl ?? '';
        _gender = fresh.gender ?? '';
        _chatId = fresh.displayChatId;
        _accountHint = fresh.accountHint ?? '';
      });
    } catch (_) {}
  }

  Future<void> _pickAvatar() async {
    if (_uploadingAvatar || _busy) return;
    XFile? picked;
    try {
      picked = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 512,
        maxHeight: 512,
        imageQuality: 85,
      );
    } catch (_) {
      if (mounted) showAppSnack(context, '无法打开相册，请检查系统权限');
      return;
    }
    if (picked == null) return;
    setState(() => _uploadingAvatar = true);
    try {
      final url = await widget.api.uploadAvatar(picked.path);
      if (!mounted) return;
      if (url.isNotEmpty) {
        setState(() => _avatarUrl = url);
        showAppSnack(context, '头像已更新');
      }
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    } finally {
      if (mounted) setState(() => _uploadingAvatar = false);
    }
  }

  Future<void> _save() async {
    if (_busy || _uploadingAvatar) return;
    final nick = _name.text.trim();
    if (nick.length < 2 || nick.length > 20) {
      showAppSnack(context, '昵称需 2–20 字');
      return;
    }
    setState(() => _busy = true);
    try {
      final updated = await widget.api.updateProfile(
        nickname: nick,
        bio: _bio.text.trim(),
        gender: _gender,
        region: _region.text.trim(),
      );
      if (!mounted) return;
      showAppSnack(context, '个人资料已保存');
      Navigator.of(context).pop(updated);
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copyId() async {
    if (_chatId.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: _chatId));
    if (mounted) showAppSnack(context, '已复制聊天号');
  }

  @override
  Widget build(BuildContext context) {
    final topPad = MediaQuery.paddingOf(context).top;
    const genders = [
      ('', '保密'),
      ('male', '男'),
      ('female', '女'),
      ('other', '其他'),
    ];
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
                      '编辑资料',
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
          Container(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
            decoration: BoxDecoration(
              color: AppColors.card,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: AppColors.line2, width: 0.6),
              boxShadow: AppColors.softShadow,
            ),
            child: Column(
              children: [
                SpringTap(
                  onTap: _uploadingAvatar ? null : _pickAvatar,
                  pressedScale: 0.94,
                  haptic: true,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      AppAvatar(
                        name: _name.text.trim().isEmpty
                            ? widget.api.store.myName
                            : _name.text.trim(),
                        imageUrl: _avatarUrl,
                        size: 86,
                      ),
                      if (_uploadingAvatar)
                        Container(
                          width: 86,
                          height: 86,
                          decoration: const BoxDecoration(
                            color: Color(0x66000000),
                            shape: BoxShape.circle,
                          ),
                          alignment: Alignment.center,
                          child: const SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: Colors.white,
                            ),
                          ),
                        )
                      else
                        Positioned(
                          right: 0,
                          bottom: 0,
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: AppColors.card,
                              shape: BoxShape.circle,
                              border: Border.all(
                                  color: AppColors.separator, width: 0.8),
                              boxShadow: AppColors.softShadow,
                            ),
                            child: const Icon(
                              Icons.camera_alt_outlined,
                              size: 15,
                              color: AppColors.iconMuted,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  '点击头像更换照片（自动压缩至 512px）',
                  style: TextStyle(fontSize: 12, color: AppColors.slate500),
                ),
                if (_chatId.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  SpringTap(
                    onTap: _copyId,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppColors.fill3,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '聊天号：$_chatId',
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppColors.slate500,
                            ),
                          ),
                          const SizedBox(width: 4),
                          const Icon(Icons.copy_rounded,
                              size: 12.5, color: AppColors.iconMuted),
                        ],
                      ),
                    ),
                  ),
                ],
                if (_accountHint.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    '绑定账号：$_accountHint',
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.slate500),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.card,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: AppColors.line2, width: 0.6),
              boxShadow: AppColors.softShadow,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: _name,
                  maxLength: 20,
                  decoration: const InputDecoration(
                    labelText: '昵称',
                    helperText: '同步到网站和聊天（2–20 字）',
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _bio,
                  maxLength: 120,
                  maxLines: 3,
                  minLines: 1,
                  decoration: const InputDecoration(
                    labelText: '个性签名',
                    hintText: '写一句介绍自己',
                  ),
                ),
                const SizedBox(height: 14),
                const Text(
                  '性别',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.slate500,
                  ),
                ),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: AppColors.fill2,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      for (final (value, label) in genders)
                        Expanded(
                          child: SpringTap(
                            onTap: () => setState(() => _gender = value),
                            pressedScale: 0.96,
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 180),
                              padding: const EdgeInsets.symmetric(vertical: 9),
                              decoration: BoxDecoration(
                                color: _gender == value
                                    ? AppColors.card
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(11),
                                boxShadow: _gender == value
                                    ? AppColors.softShadow
                                    : null,
                              ),
                              alignment: Alignment.center,
                              child: Text(
                                label,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: _gender == value
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  color: _gender == value
                                      ? AppColors.ink
                                      : AppColors.slate500,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _region,
                  maxLength: 40,
                  decoration: const InputDecoration(
                    labelText: '地区',
                    hintText: '例如：上海',
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          SpringTap(
            onTap: _busy || _uploadingAvatar ? null : _save,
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
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.2,
                        color: Colors.white,
                      ),
                    )
                  : const Text(
                      '保存资料',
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
    );
  }
}
