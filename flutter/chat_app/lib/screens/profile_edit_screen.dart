import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../api.dart';
import '../models.dart';
import '../theme.dart';
import '../utils/ui.dart';
import '../widgets/app_avatar.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/sheet_parts.dart';
import 'image_preview_screen.dart';

/// 微信式个人信息页：每项点击即改即存，无多余表单与解释文字。
class ProfileEditScreen extends StatefulWidget {
  final ApiClient api;
  final UserProfile? initial;

  const ProfileEditScreen({super.key, required this.api, this.initial});

  @override
  State<ProfileEditScreen> createState() => _ProfileEditScreenState();
}

class _ProfileEditScreenState extends State<ProfileEditScreen> {
  late UserProfile _profile;
  bool _uploadingAvatar = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final store = widget.api.store;
    final p = widget.initial;
    _profile = p ??
        UserProfile(
          pid: store.myPid,
          name: store.myName,
          avatarUrl: store.myAvatar,
          bio: store.myBio,
          gender: store.myGender,
          region: store.myRegion,
          self: true,
        );
    _loadLatest();
  }

  Future<void> _loadLatest() async {
    try {
      final fresh = await widget.api.myProfile();
      if (!mounted) return;
      setState(() => _profile = fresh);
    } catch (_) {}
  }

  Future<void> _onAvatarTap() async {
    if (_uploadingAvatar || _saving) return;
    final hasAvatar = (_profile.avatarUrl?.trim().startsWith('http') ?? false);
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: LiquidGlass(
            borderRadius: BorderRadius.circular(24),
            blur: 32,
            tint: AppColors.glassBgStrong,
            boxShadow: AppColors.dockShadow,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 10, bottom: 4),
                  child: SheetHandle(),
                ),
                _sheetAction(ctx, '从相册选择', 'gallery'),
                const Divider(height: 0.5, thickness: 0.5),
                _sheetAction(ctx, '拍照', 'camera'),
                if (hasAvatar) ...[
                  const Divider(height: 0.5, thickness: 0.5),
                  _sheetAction(ctx, '查看大图', 'preview'),
                ],
                const Divider(height: 0.5, thickness: 0.5),
                _sheetAction(ctx, '取消', null, muted: true),
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'preview') {
      Navigator.of(context).push(
        PageRouteBuilder(
          pageBuilder: (_, __, ___) => ImagePreviewScreen(
            url: _profile.avatarUrl!.trim(),
            heroTag: 'my-avatar',
          ),
          transitionsBuilder: (_, animation, __, child) =>
              FadeTransition(opacity: animation, child: child),
          transitionDuration: const Duration(milliseconds: 180),
        ),
      );
      return;
    }
    await _pickAndUploadAvatar(
      choice == 'camera' ? ImageSource.camera : ImageSource.gallery,
    );
  }

  Widget _sheetAction(BuildContext ctx, String label, String? value,
      {bool muted = false}) {
    return InkWell(
      onTap: () => Navigator.of(ctx).pop(value),
      child: SizedBox(
        height: 52,
        width: double.infinity,
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 16,
              fontWeight: muted ? FontWeight.w500 : FontWeight.w600,
              color: muted ? AppColors.slate500 : AppColors.ink,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _pickAndUploadAvatar(ImageSource source) async {
    XFile? picked;
    try {
      picked = await ImagePicker().pickImage(
        source: source,
        maxWidth: 512,
        maxHeight: 512,
        imageQuality: 85,
      );
    } catch (_) {
      if (mounted) {
        showAppSnack(context, source == ImageSource.camera ? '无法打开相机' : '无法打开相册');
      }
      return;
    }
    if (picked == null) return;
    setState(() => _uploadingAvatar = true);
    try {
      final url = await widget.api.uploadAvatar(picked.path);
      if (!mounted) return;
      if (url.isNotEmpty) {
        setState(() {
          _profile = UserProfile(
            pid: _profile.pid,
            name: _profile.name,
            avatarUrl: url,
            bio: _profile.bio,
            gender: _profile.gender,
            region: _profile.region,
            createdAt: _profile.createdAt,
            lastSeenAt: _profile.lastSeenAt,
            chatId: _profile.chatId,
            accountHint: _profile.accountHint,
            groupId: _profile.groupId,
            groupName: _profile.groupName,
            self: true,
          );
        });
        showAppSnack(context, '头像已更新');
      }
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    } finally {
      if (mounted) setState(() => _uploadingAvatar = false);
    }
  }

  Future<void> _savePatch({
    String? nickname,
    String? bio,
    String? gender,
    String? region,
  }) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final updated = await widget.api.updateProfile(
        nickname: nickname,
        bio: bio,
        gender: gender,
        region: region,
      );
      if (!mounted) return;
      setState(() => _profile = updated);
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _editText({
    required String title,
    required String initial,
    required int maxLength,
    int maxLines = 1,
    String? hint,
    int minLength = 0,
    required Future<void> Function(String value) onSave,
  }) async {
    final controller = TextEditingController(text: initial);
    String? inlineError;
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final insets = MediaQuery.viewInsetsOf(ctx);
          return Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, insets.bottom + 16),
            child: LiquidGlass(
              borderRadius: BorderRadius.circular(24),
              blur: 32,
              tint: AppColors.glassBgStrong,
              boxShadow: AppColors.dockShadow,
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SheetHandle(),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      TextButton(
                        onPressed: () => Navigator.of(ctx).pop(),
                        child: const Text('取消',
                            style: TextStyle(color: AppColors.slate500)),
                      ),
                      Expanded(
                        child: Text(
                          title,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          final v = controller.text.trim();
                          if (minLength > 0 && v.length < minLength) {
                            setSheetState(
                                () => inlineError = '$title至少 $minLength 字');
                            return;
                          }
                          Navigator.of(ctx).pop(v);
                        },
                        child: const Text('保存',
                            style: TextStyle(fontWeight: FontWeight.w700)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: controller,
                    autofocus: true,
                    maxLength: maxLength,
                    maxLines: maxLines,
                    minLines: 1,
                    decoration: InputDecoration(
                      hintText: hint ?? title,
                      counterText: '',
                      errorText: inlineError,
                    ),
                    onChanged: (_) {
                      if (inlineError != null) {
                        setSheetState(() => inlineError = null);
                      }
                    },
                    onSubmitted: maxLines == 1
                        ? (_) {
                            final v = controller.text.trim();
                            if (minLength > 0 && v.length < minLength) {
                              setSheetState(
                                  () => inlineError = '$title至少 $minLength 字');
                              return;
                            }
                            Navigator.of(ctx).pop(v);
                          }
                        : null,
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    controller.dispose();
    if (result != null && mounted) {
      await onSave(result);
    }
  }

  Future<void> _pickGender() async {
    const options = [
      ('male', '男'),
      ('female', '女'),
      ('other', '其他'),
      ('', '保密'),
    ];
    final current = _profile.gender ?? '';
    final picked = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: LiquidGlass(
            borderRadius: BorderRadius.circular(24),
            blur: 32,
            tint: AppColors.glassBgStrong,
            boxShadow: AppColors.dockShadow,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 10, bottom: 4),
                  child: SheetHandle(),
                ),
                for (var i = 0; i < options.length; i++) ...[
                  if (i > 0) const Divider(height: 0.5, thickness: 0.5),
                  InkWell(
                    onTap: () => Navigator.of(ctx).pop(options[i].$1),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 20, vertical: 15),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              options[i].$2,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w500,
                                color: AppColors.ink,
                              ),
                            ),
                          ),
                          if (current == options[i].$1)
                            const Icon(Icons.check_rounded,
                                size: 20, color: AppColors.accentText),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    if (picked != null && picked != current && mounted) {
      await _savePatch(gender: picked);
    }
  }

  Future<void> _copyId() async {
    final id = _profile.displayChatId;
    if (id.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: id));
    if (mounted) showAppSnack(context, '已复制');
  }

  Widget _row({
    required String label,
    required Widget trailing,
    VoidCallback? onTap,
  }) {
    return SpringTap(
      onTap: onTap,
      pressedScale: 0.99,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Text(
              label,
              style: const TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w500,
                color: AppColors.ink,
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: trailing,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _valueChevron(String text, {int maxLines = 1, bool mono = false}) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            text,
            maxLines: maxLines,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.right,
            style: TextStyle(
              fontSize: 14.5,
              color: AppColors.slate500,
              fontFeatures: mono ? const [FontFeature.tabularFigures()] : null,
            ),
          ),
        ),
        const SizedBox(width: 4),
        const Icon(Icons.chevron_right_rounded,
            size: 20, color: AppColors.label3),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final topPad = MediaQuery.paddingOf(context).top;
    final name = _profile.name.isEmpty ? '未命名' : _profile.name;
    final gender =
        _profile.genderLabel.isEmpty ? '保密' : _profile.genderLabel;
    final region = (_profile.region?.trim().isNotEmpty ?? false)
        ? _profile.region!.trim()
        : '未设置';
    final bio = (_profile.bio?.trim().isNotEmpty ?? false)
        ? _profile.bio!.trim()
        : '未设置';

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_profile);
      },
      child: Scaffold(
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
                        tooltip: MaterialLocalizations.of(context)
                            .backButtonTooltip,
                        icon: Icons.arrow_back_ios_new_rounded,
                        size: 38,
                        onPressed: () => Navigator.of(context).pop(_profile),
                      ),
                      const SizedBox(width: 8),
                      const Text(
                        '个人信息',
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
            if (_saving || _uploadingAvatar)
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
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  _row(
                    label: '头像',
                    onTap: _uploadingAvatar ? null : _onAvatarTap,
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Stack(
                          alignment: Alignment.center,
                          children: [
                            Hero(
                              tag: 'my-avatar',
                              child: AppAvatar(
                                name: name,
                                imageUrl: _profile.avatarUrl,
                                size: 54,
                              ),
                            ),
                            if (_uploadingAvatar)
                              Container(
                                width: 54,
                                height: 54,
                                decoration: const BoxDecoration(
                                  color: Color(0x66000000),
                                  shape: BoxShape.circle,
                                ),
                                alignment: Alignment.center,
                                child: const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(width: 4),
                        const Icon(Icons.chevron_right_rounded,
                            size: 20, color: AppColors.label3),
                      ],
                    ),
                  ),
                  const Divider(indent: 16, height: 0.5, thickness: 0.5),
                  _row(
                    label: '名字',
                    onTap: () => _editText(
                      title: '名字',
                      initial: _profile.name,
                      minLength: 2,
                      maxLength: 20,
                      onSave: (v) => _savePatch(nickname: v),
                    ),
                    trailing: _valueChevron(name),
                  ),
                  const Divider(indent: 16, height: 0.5, thickness: 0.5),
                  _row(
                    label: '聊天号',
                    onTap: _copyId,
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _profile.displayChatId,
                          style: const TextStyle(
                            fontSize: 14.5,
                            color: AppColors.slate500,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                        const SizedBox(width: 6),
                        const Icon(Icons.copy_rounded,
                            size: 15, color: AppColors.label3),
                      ],
                    ),
                  ),
                  const Divider(indent: 16, height: 0.5, thickness: 0.5),
                  _row(
                    label: '所属分组',
                    onTap: null,
                    trailing: Text(
                      (_profile.groupName?.trim().isNotEmpty ?? false)
                          ? _profile.groupName!.trim()
                          : '未分组',
                      style: const TextStyle(
                        fontSize: 14.5,
                        color: AppColors.slate500,
                      ),
                    ),
                  ),
                  const Divider(indent: 16, height: 0.5, thickness: 0.5),
                  _row(
                    label: '性别',
                    onTap: _pickGender,
                    trailing: _valueChevron(gender),
                  ),
                  const Divider(indent: 16, height: 0.5, thickness: 0.5),
                  _row(
                    label: '地区',
                    onTap: () => _editText(
                      title: '地区',
                      initial: _profile.region ?? '',
                      maxLength: 40,
                      hint: '例如：上海',
                      onSave: (v) => _savePatch(region: v),
                    ),
                    trailing: _valueChevron(region),
                  ),
                  const Divider(indent: 16, height: 0.5, thickness: 0.5),
                  _row(
                    label: '个性签名',
                    onTap: () => _editText(
                      title: '个性签名',
                      initial: _profile.bio ?? '',
                      maxLength: 120,
                      maxLines: 3,
                      onSave: (v) => _savePatch(bio: v),
                    ),
                    trailing: _valueChevron(bio, maxLines: 2),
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
