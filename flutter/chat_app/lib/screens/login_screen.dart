import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../config.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets/liquid_glass.dart';
import 'conversations_screen.dart';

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
  final _passwordController = TextEditingController();
  final _passwordFocus = FocusNode();

  bool _busy = false;
  bool _showServer = false;
  bool _obscure = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _baseController.text = widget.store.baseUrl.isEmpty
        ? AppConfig.defaultBaseUrl
        : widget.store.baseUrl;
    _proxy.text = widget.store.proxy;
    _accountController.text = widget.store.lastAccount;
    _accountController.addListener(_onInputChanged);
    _passwordController.addListener(_onInputChanged);
  }

  @override
  void dispose() {
    _baseController.dispose();
    _proxy.dispose();
    _accountController.dispose();
    _passwordController.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  void _onInputChanged() {
    if (!mounted) return;
    setState(() => _error = null);
  }

  bool get _canSubmit =>
      !_busy &&
      _accountController.text.trim().isNotEmpty &&
      _passwordController.text.isNotEmpty;

  String get _hostLabel {
    final raw = _baseController.text.trim();
    final host = raw
        .replaceFirst(RegExp(r'^https?://'), '')
        .replaceAll(RegExp(r'/+$'), '');
    return host.isEmpty
        ? AppConfig.defaultBaseUrl.replaceFirst(RegExp(r'^https?://'), '')
        : host;
  }

  Future<void> _login() async {
    if (!_canSubmit) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    final baseUrl = _baseController.text.trim().replaceAll(RegExp(r'/+$'), '');
    try {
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
      final api = ApiClient(baseUrl: baseUrl, store: widget.store);
      await api.login(_accountController.text.trim(), _passwordController.text);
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
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } catch (_) {
      setState(() => _error = '登录失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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
              // Ambient luminous mesh backdrop so the floating glass card refracts softly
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
                        horizontal: 20, vertical: 24),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 410),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _buildBrandHeader(),
                          const SizedBox(height: 26),
                          _buildGlassForm(),
                          const SizedBox(height: 18),
                          const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 16),
                            child: Text(
                              '账号与网站完全共用，登录即同步历史会话。',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                height: 1.5,
                                color: AppColors.slate500,
                              ),
                            ),
                          ),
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
    return Column(
      children: [
        Container(
          width: 82,
          height: 82,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(23),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.9),
              width: 1.5,
            ),
            boxShadow: const [
              BoxShadow(
                color: Color(0x240F1423),
                blurRadius: 28,
                offset: Offset(0, 12),
              ),
              BoxShadow(
                color: Color(0x14007AFF),
                blurRadius: 18,
                offset: Offset(0, 4),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(21.5),
            child: Image.asset('assets/logo.png', fit: BoxFit.cover),
          ),
        ),
        const SizedBox(height: 16),
        const Text(
          'WenHeChat',
          style: TextStyle(
            fontSize: 28,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.6,
            color: AppColors.ink,
          ),
        ),
        const SizedBox(height: 4),
        const Text(
          '轻巧、私密的跨端实时对话',
          style: TextStyle(
            fontSize: 14,
            color: AppColors.ink2,
          ),
        ),
      ],
    );
  }

  Widget _buildGlassForm() {
    return LiquidGlass(
      borderRadius: BorderRadius.circular(26),
      blur: 32,
      padding: const EdgeInsets.fromLTRB(22, 24, 22, 16),
      boxShadow: AppColors.dockShadow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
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
            onSubmitted: (_) => _passwordFocus.requestFocus(),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _passwordController,
            focusNode: _passwordFocus,
            enabled: !_busy,
            obscureText: _obscure,
            textInputAction: TextInputAction.done,
            autofillHints: const [AutofillHints.password],
            decoration: InputDecoration(
              labelText: '密码',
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
            onSubmitted: (_) => _login(),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
            child: _error == null
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.only(top: 14),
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
          const SizedBox(height: 18),
          SpringTap(
            onTap: _canSubmit ? _login : null,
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
                      '登录',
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
          Center(
            child: SpringTap(
              onTap: () => setState(() => _showServer = !_showServer),
              pressedScale: 0.95,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.dns_outlined,
                        size: 14, color: AppColors.slate600),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        _showServer ? '收起服务器设置' : '服务器：$_hostLabel',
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
          AnimatedSize(
            duration: const Duration(milliseconds: 280),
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
                            helperText: '建议使用 HTTPS，HTTP 将明文传输账号信息',
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _proxy,
                          enabled: !_busy,
                          autocorrect: false,
                          decoration: const InputDecoration(
                            labelText: 'HTTP 代理（选填）',
                            helperText: '主机:端口，留空直连。仅用于消息与文件。',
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
