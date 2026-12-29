import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../config.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets/liquid_glass.dart';
import 'conversations_screen.dart';

enum _AuthMode { login, register, forgot }

class LoginScreen extends StatefulWidget {
  final AuthStore store;

  const LoginScreen({super.key, required this.store});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _baseController = TextEditingController();
  final _proxy = TextEditingController();
  final _accountController = TextEditingController();
  final _nicknameController = TextEditingController();
  final _codeController = TextEditingController();
  final _passwordController = TextEditingController();
  final _passwordFocus = FocusNode();

  _AuthMode _mode = _AuthMode.login;
  bool _busy = false;
  bool _sendingCode = false;
  bool _showServer = false;
  bool _obscure = true;
  String? _error;
  String? _notice;

  int _cooldown = 0;
  Timer? _cooldownTimer;

  String? _captchaToken;
  int _captchaTargetX = 0;
  double _captchaDragX = 0;
  bool _captchaLoading = false;
  bool _captchaVerified = false;

  static const double _captchaMax = 260;

  @override
  void initState() {
    super.initState();
    _baseController.text = widget.store.baseUrl.isEmpty
        ? AppConfig.defaultBaseUrl
        : widget.store.baseUrl;
    _proxy.text = widget.store.proxy;
    _accountController.text = widget.store.lastAccount;
    for (final c in [
      _accountController,
      _nicknameController,
      _codeController,
      _passwordController,
    ]) {
      c.addListener(_onInputChanged);
    }
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _baseController.dispose();
    _proxy.dispose();
    _accountController.dispose();
    _nicknameController.dispose();
    _codeController.dispose();
    _passwordController.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  void _onInputChanged() {
    if (!mounted) return;
    setState(() {
      _error = null;
      _notice = null;
    });
  }

  bool get _canSubmit {
    if (_busy) return false;
    final acc = _accountController.text.trim();
    final pwd = _passwordController.text;
    if (acc.isEmpty || pwd.isEmpty) return false;
    if (_mode == _AuthMode.register) {
      return _nicknameController.text.trim().isNotEmpty &&
          _codeController.text.trim().isNotEmpty &&
          _captchaVerified;
    }
    if (_mode == _AuthMode.forgot) {
      return _codeController.text.trim().isNotEmpty;
    }
    return true;
  }

  String get _hostLabel {
    final raw = _baseController.text.trim();
    final host = raw
        .replaceFirst(RegExp(r'^https?://'), '')
        .replaceAll(RegExp(r'/+$'), '');
    return host.isEmpty
        ? AppConfig.defaultBaseUrl.replaceFirst(RegExp(r'^https?://'), '')
        : host;
  }

  Future<ApiClient> _prepareApi() async {
    final baseUrl = _baseController.text.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(baseUrl);
    if (uri == null ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        !['http', 'https'].contains(uri.scheme) ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.path.isNotEmpty) {
      throw ApiException('请输入完整的服务器地址，例如 https://wenheblue.cn');
    }
    if (!ApiClient.validProxy(_proxy.text.trim())) {
      throw ApiException('代理格式应为 主机:端口');
    }
    await widget.store.setProxy(_proxy.text.trim());
    return ApiClient(baseUrl: baseUrl, store: widget.store);
  }

  void _switchMode(_AuthMode mode, {String? notice}) {
    setState(() {
      _mode = mode;
      _error = null;
      _notice = notice;
      _captchaToken = null;
      _captchaVerified = false;
      _captchaDragX = 0;
    });
    if (mode == _AuthMode.register) {
      unawaited(_loadCaptcha());
    }
  }

  Future<void> _loadCaptcha() async {
    if (_captchaLoading) return;
    setState(() {
      _captchaLoading = true;
      _captchaVerified = false;
      _captchaDragX = 0;
    });
    try {
      final api = await _prepareApi();
      final res = await api.fetchCaptcha();
      if (!mounted) return;
      setState(() {
        _captchaToken = res.token;
        _captchaTargetX = res.targetX;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = '滑动验证加载失败，点击重试');
    } finally {
      if (mounted) setState(() => _captchaLoading = false);
    }
  }

  Future<void> _sendCode() async {
    if (_sendingCode || _cooldown > 0 || _busy) return;
    final account = _accountController.text.trim();
    if (!ApiClient.isValidAccount(account)) {
      setState(() => _error = '请输入正确的手机号或邮箱');
      return;
    }
    setState(() {
      _sendingCode = true;
      _error = null;
      _notice = null;
    });
    try {
      final api = await _prepareApi();
      await api.sendCode(account);
      if (!mounted) return;
      _cooldownTimer?.cancel();
      setState(() {
        _cooldown = 60;
        _notice = '验证码已发送';
      });
      _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted) {
          timer.cancel();
          return;
        }
        setState(() {
          _cooldown = (_cooldown - 1).clamp(0, 60);
          if (_cooldown == 0) timer.cancel();
        });
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = '验证码发送失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _sendingCode = false);
    }
  }

  Future<void> _submit() async {
    if (!_canSubmit) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    final baseUrl = _baseController.text.trim().replaceAll(RegExp(r'/+$'), '');
    final account = _accountController.text.trim();
    final password = _passwordController.text;
    try {
      final api = await _prepareApi();
      if (_mode == _AuthMode.login) {
        await api.login(account, password);
        await _enterApp(api, baseUrl);
      } else if (_mode == _AuthMode.register) {
        if (!ApiClient.isValidAccount(account)) {
          throw ApiException('请输入正确的手机号或邮箱');
        }
        final nickname = _nicknameController.text.trim();
        if (nickname.length < 2 || nickname.length > 20) {
          throw ApiException('昵称需 2–20 字');
        }
        final code = _codeController.text.trim();
        if (!RegExp(r'^\d{6}$').hasMatch(code)) {
          throw ApiException('请输入 6 位验证码');
        }
        if (password.length < 6 || password.length > 40) {
          throw ApiException('密码需 6–40 个字符');
        }
        if (utf8.encode(password).length > 72) {
          throw ApiException('密码不能超过 72 字节');
        }
        if (!_captchaVerified || _captchaToken == null) {
          throw ApiException('请先完成滑动验证');
        }
        try {
          await api.register(
            account: account,
            password: password,
            nickname: nickname,
            code: code,
            captchaToken: _captchaToken!,
            captchaX: _captchaDragX.round(),
          );
        } catch (_) {
          if (mounted) {
            setState(() {
              _captchaToken = null;
              _captchaVerified = false;
              _captchaDragX = 0;
            });
            unawaited(_loadCaptcha());
          }
          rethrow;
        }
        await _enterApp(api, baseUrl);
      } else {
        if (!ApiClient.isValidAccount(account)) {
          throw ApiException('请输入正确的手机号或邮箱');
        }
        final code = _codeController.text.trim();
        if (!RegExp(r'^\d{6}$').hasMatch(code)) {
          throw ApiException('请输入 6 位验证码');
        }
        if (password.length < 6 || password.length > 40) {
          throw ApiException('密码需 6–40 个字符');
        }
        if (utf8.encode(password).length > 72) {
          throw ApiException('密码不能超过 72 字节');
        }
        await api.resetPassword(
          account: account,
          code: code,
          newPassword: password,
        );
        if (!mounted) return;
        _passwordController.clear();
        _codeController.clear();
        _switchMode(_AuthMode.login, notice: '密码已重置，请登录');
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error =
            _mode == _AuthMode.register ? '注册失败，请稍后重试' : '操作失败，请稍后重试');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _enterApp(ApiClient api, String baseUrl) async {
    try {
      if (!await api.chatEnabled()) throw ApiException('请联系管理员开通聊天权限');
    } catch (_) {
      await widget.store.clear();
      rethrow;
    }
    await widget.store.saveBaseUrl(baseUrl);
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => ConversationsScreen(store: widget.store),
      ),
    );
  }

  Widget _ambientOrb(double size, Color color) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: [color, color.withValues(alpha: 0)],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.dark,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => FocusScope.of(context).unfocus(),
        child: Scaffold(
          backgroundColor: AppColors.bg,
          body: Stack(
            children: [
              Positioned(
                top: -120,
                left: -90,
                child: _ambientOrb(360, const Color(0x33007AFF)),
              ),
              Positioned(
                top: 120,
                right: -110,
                child: _ambientOrb(320, const Color(0x285E5CE6)),
              ),
              Positioned(
                bottom: -100,
                left: 40,
                child: _ambientOrb(300, const Color(0x2234C759)),
              ),
              SafeArea(
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 20, vertical: 20),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 410),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _buildBrandHeader(),
                          const SizedBox(height: 20),
                          _buildGlassForm(),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBrandHeader() {
    final compact = _mode != _AuthMode.login;
    final logoSize = compact ? 58.0 : 76.0;
    return Column(
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          width: logoSize,
          height: logoSize,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(compact ? 17 : 22),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.9),
              width: 1.5,
            ),
            boxShadow: const [
              BoxShadow(
                color: Color(0x240F1423),
                blurRadius: 24,
                offset: Offset(0, 10),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(compact ? 15.5 : 20.5),
            child: Image.asset('assets/logo.png', fit: BoxFit.cover),
          ),
        ),
        const SizedBox(height: 12),
        const Text(
          'WenHeChat',
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.6,
            color: AppColors.ink,
          ),
        ),
      ],
    );
  }

  Widget _buildModeTabs() {
    Widget tab(_AuthMode target, String label) {
      final selected = _mode == target;
      return Expanded(
        child: SpringTap(
          onTap: _busy ? null : () => _switchMode(target),
          pressedScale: 0.96,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.symmetric(vertical: 9),
            decoration: BoxDecoration(
              color: selected ? AppColors.card : Colors.transparent,
              borderRadius: BorderRadius.circular(999),
              boxShadow: selected ? AppColors.softShadow : null,
            ),
            alignment: Alignment.center,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 14,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? AppColors.ink : AppColors.slate500,
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AppColors.fill2,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        children: [
          tab(_AuthMode.login, '登录'),
          tab(_AuthMode.register, '注册'),
        ],
      ),
    );
  }

  Widget _buildCaptchaBar() {
    const knobWidth = 44.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final travel = (width - knobWidth).clamp(1.0, double.infinity);
        final knobLeft = (_captchaDragX / _captchaMax) * travel;
        final targetLeft = (_captchaTargetX / _captchaMax) * travel;

        void updateDrag(double localX) {
          if (_captchaVerified || _captchaToken == null) return;
          final px = (localX - knobWidth / 2).clamp(0.0, travel);
          setState(() {
            _captchaDragX = (px / travel) * _captchaMax;
            _error = null;
          });
        }

        void endDrag() {
          if (_captchaVerified || _captchaToken == null) return;
          if ((_captchaDragX.round() - _captchaTargetX).abs() <= 5) {
            HapticFeedback.lightImpact();
            setState(() {
              _captchaVerified = true;
              _captchaDragX = _captchaTargetX.toDouble();
              _error = null;
            });
          } else {
            setState(() {
              _captchaDragX = 0;
              _error = '请将滑块对齐目标框';
            });
          }
        }

        return GestureDetector(
          onTap: () {
            if (!_captchaVerified && _captchaToken == null && !_captchaLoading) {
              _loadCaptcha();
            }
          },
          onHorizontalDragStart: (d) => updateDrag(d.localPosition.dx),
          onHorizontalDragUpdate: (d) => updateDrag(d.localPosition.dx),
          onHorizontalDragEnd: (_) => endDrag(),
          child: Container(
            height: 46,
            decoration: BoxDecoration(
              color: _captchaVerified ? AppColors.okBg : AppColors.fill2,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: _captchaVerified ? AppColors.ok : AppColors.separator,
                width: 1,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              children: [
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: (knobLeft + knobWidth / 2).clamp(0.0, width),
                  child: Container(
                    color: _captchaVerified
                        ? AppColors.ok.withValues(alpha: 0.16)
                        : AppColors.accentSoft,
                  ),
                ),
                if (!_captchaVerified && _captchaToken != null)
                  Positioned(
                    left: targetLeft,
                    top: 4,
                    bottom: 4,
                    width: knobWidth,
                    child: Container(
                      decoration: BoxDecoration(
                        color: AppColors.accent.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: AppColors.accent.withValues(alpha: 0.7),
                          width: 1.4,
                        ),
                      ),
                    ),
                  ),
                Center(
                  child: Text(
                    _captchaVerified
                        ? '已通过滑动验证'
                        : _captchaLoading
                            ? '正在加载验证…'
                            : _captchaToken != null
                                ? '向右拖动滑块对齐'
                                : '点击加载滑动验证',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight:
                          _captchaVerified ? FontWeight.w600 : FontWeight.w500,
                      color: _captchaVerified
                          ? AppColors.okText
                          : AppColors.slate500,
                    ),
                  ),
                ),
                Positioned(
                  left: knobLeft,
                  top: 3,
                  bottom: 3,
                  width: knobWidth,
                  child: Container(
                    decoration: BoxDecoration(
                      color: _captchaVerified ? AppColors.ok : AppColors.card,
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(
                        color: _captchaVerified
                            ? Colors.transparent
                            : AppColors.separator,
                        width: 0.7,
                      ),
                      boxShadow: AppColors.softShadow,
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      _captchaVerified
                          ? Icons.check_rounded
                          : Icons.arrow_forward_rounded,
                      size: 18,
                      color: _captchaVerified
                          ? Colors.white
                          : AppColors.accentText,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildGlassForm() {
    final isLogin = _mode == _AuthMode.login;
    final isReg = _mode == _AuthMode.register;
    final isForgot = _mode == _AuthMode.forgot;
    final submitLabel = isLogin ? '登录' : (isReg ? '注册并登录' : '重置密码');

    return LiquidGlass(
      borderRadius: BorderRadius.circular(26),
      blur: 32,
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 14),
      boxShadow: AppColors.dockShadow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!isForgot) ...[
            _buildModeTabs(),
            const SizedBox(height: 16),
          ] else ...[
            const Padding(
              padding: EdgeInsets.only(bottom: 14),
              child: Text(
                '重置密码',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
            ),
          ],
          TextField(
            controller: _accountController,
            enabled: !_busy,
            textInputAction: TextInputAction.next,
            autocorrect: false,
            autofillHints: const [AutofillHints.username],
            decoration: const InputDecoration(
              labelText: '手机号或邮箱',
              prefixIcon: Icon(Icons.person_outline,
                  size: 20, color: AppColors.slate500),
            ),
            onSubmitted: (_) {
              if (isLogin) _passwordFocus.requestFocus();
            },
          ),
          if (isReg) ...[
            const SizedBox(height: 10),
            TextField(
              controller: _nicknameController,
              enabled: !_busy,
              maxLength: 20,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: '昵称（2–20 字）',
                counterText: '',
                prefixIcon: Icon(Icons.badge_outlined,
                    size: 20, color: AppColors.slate500),
              ),
            ),
          ],
          if (!isLogin) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _codeController,
                    enabled: !_busy,
                    keyboardType: TextInputType.number,
                    maxLength: 6,
                    textInputAction: TextInputAction.next,
                    autofillHints: const [AutofillHints.oneTimeCode],
                    decoration: const InputDecoration(
                      labelText: '验证码',
                      counterText: '',
                      prefixIcon: Icon(Icons.verified_user_outlined,
                          size: 20, color: AppColors.slate500),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  height: 50,
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(102, 50),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      backgroundColor: AppColors.card,
                      side: const BorderSide(color: AppColors.separator),
                    ),
                    onPressed: (_busy || _sendingCode || _cooldown > 0)
                        ? null
                        : _sendCode,
                    child: Text(
                      _sendingCode
                          ? '发送中'
                          : _cooldown > 0
                              ? '${_cooldown}s'
                              : '获取验证码',
                      style: const TextStyle(fontSize: 13.5),
                    ),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          TextField(
            controller: _passwordController,
            focusNode: _passwordFocus,
            enabled: !_busy,
            obscureText: _obscure,
            textInputAction: TextInputAction.done,
            autofillHints: isLogin
                ? const [AutofillHints.password]
                : const [AutofillHints.newPassword],
            decoration: InputDecoration(
              labelText: isLogin
                  ? '密码'
                  : (isReg ? '设置密码（6–40 位）' : '新密码（6–40 位）'),
              prefixIcon: const Icon(Icons.lock_outline,
                  size: 20, color: AppColors.slate500),
              suffixIcon: IconButton(
                onPressed: () => setState(() => _obscure = !_obscure),
                tooltip: _obscure ? '显示密码' : '隐藏密码',
                icon: Icon(
                  _obscure
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 19,
                  color: AppColors.slate500,
                ),
              ),
            ),
            onSubmitted: (_) => _submit(),
          ),
          if (isReg) ...[
            const SizedBox(height: 12),
            _buildCaptchaBar(),
          ],
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            child: _notice == null
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 9),
                      decoration: BoxDecoration(
                        color: AppColors.okBg,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        _notice!,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppColors.okText,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            child: _error == null
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: AppColors.critBg,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: AppColors.crit.withValues(alpha: 0.24),
                          width: 0.8,
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Padding(
                            padding: EdgeInsets.only(top: 1),
                            child: Icon(Icons.error_outline,
                                size: 16, color: AppColors.redFill),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _error!,
                              style: const TextStyle(
                                fontSize: 12.5,
                                height: 1.4,
                                color: AppColors.critText,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
          const SizedBox(height: 16),
          SpringTap(
            onTap: _canSubmit ? _submit : null,
            pressedScale: 0.96,
            haptic: true,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              height: 50,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(15),
                gradient: _canSubmit
                    ? const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [AppColors.accent, AppColors.accentFill],
                      )
                    : null,
                color: _canSubmit ? null : AppColors.fill,
                boxShadow: _canSubmit
                    ? const [
                        BoxShadow(
                          color: Color(0x420071EC),
                          blurRadius: 16,
                          offset: Offset(0, 6),
                        ),
                      ]
                    : null,
              ),
              alignment: Alignment.center,
              child: _busy
                  ? const SizedBox(
                      height: 19,
                      width: 19,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.2,
                        color: Colors.white,
                      ),
                    )
                  : Text(
                      submitLabel,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.2,
                        color: _canSubmit ? Colors.white : AppColors.slate400,
                      ),
                    ),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (isLogin)
                TextButton(
                  onPressed: _busy ? null : () => _switchMode(_AuthMode.forgot),
                  child: const Text('忘记密码',
                      style:
                          TextStyle(fontSize: 12.5, color: AppColors.slate500)),
                )
              else if (isForgot)
                TextButton(
                  onPressed: _busy ? null : () => _switchMode(_AuthMode.login),
                  child: const Text('返回登录',
                      style:
                          TextStyle(fontSize: 12.5, color: AppColors.slate500)),
                ),
              Flexible(
                child: SpringTap(
                  onTap: () => setState(() => _showServer = !_showServer),
                  pressedScale: 0.95,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 10),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.dns_outlined,
                            size: 14, color: AppColors.slate600),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            _showServer ? '收起服务器' : _hostLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              color: AppColors.slate600,
                            ),
                          ),
                        ),
                        Icon(
                          _showServer ? Icons.expand_less : Icons.expand_more,
                          size: 16,
                          color: AppColors.slate600,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 260),
            curve: const Cubic(0.32, 0.72, 0, 1),
            child: !_showServer
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.only(top: 6, bottom: 4),
                    child: Column(
                      children: [
                        TextField(
                          controller: _baseController,
                          enabled: !_busy,
                          keyboardType: TextInputType.url,
                          autocorrect: false,
                          decoration: const InputDecoration(
                            labelText: '服务器地址',
                            hintText: 'https://wenheblue.cn',
                            prefixIcon: Icon(Icons.link_outlined,
                                size: 20, color: AppColors.slate500),
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _proxy,
                          enabled: !_busy,
                          autocorrect: false,
                          decoration: const InputDecoration(
                            labelText: 'HTTP 代理（选填）',
                            hintText: '主机:端口',
                            prefixIcon: Icon(Icons.lan_outlined,
                                size: 20, color: AppColors.slate500),
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
