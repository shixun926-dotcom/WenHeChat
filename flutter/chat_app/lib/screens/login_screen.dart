import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../config.dart';
import '../store.dart';
import '../theme.dart';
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

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.dark
          .copyWith(statusBarColor: Colors.transparent),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => FocusScope.of(context).unfocus(),
        child: Scaffold(
          body: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color(0xFFDFEEFF),
                  Color(0xFFF8FAFE),
                  Color(0xFFEBE9FF)
                ],
              ),
            ),
            child: SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: _buildForm(),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildForm() {
    return Container(
      padding: const EdgeInsets.fromLTRB(22, 32, 22, 20),
      decoration: BoxDecoration(
        color: const Color(0xEEFFFFFF),
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: Colors.white),
        boxShadow: AppColors.hoverShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: Image.asset('assets/logo.png',
                  width: 68, height: 68, fit: BoxFit.cover),
            ),
          ),
          const SizedBox(height: 16),
          const Text(
            'WenHeChat',
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.8,
                color: AppColors.ink),
          ),
          const SizedBox(height: 6),
          const Text(
            '使用网站账号登录，同步手机和电脑上的消息',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: AppColors.slate500),
          ),
          const SizedBox(height: 28),
          TextField(
            controller: _accountController,
            enabled: !_busy,
            textInputAction: TextInputAction.next,
            autocorrect: false,
            autofillHints: const [AutofillHints.username],
            decoration: const InputDecoration(
              labelText: '手机号或邮箱',
            ),
            onSubmitted: (_) => _passwordFocus.requestFocus(),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _passwordController,
            focusNode: _passwordFocus,
            enabled: !_busy,
            obscureText: _obscure,
            textInputAction: TextInputAction.done,
            autofillHints: const [AutofillHints.password],
            decoration: InputDecoration(
              labelText: '密码',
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
          if (_error != null) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.critBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: AppColors.crit.withValues(alpha: 0.18),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 1),
                    child: Icon(
                      Icons.error_outline,
                      size: 16,
                      color: AppColors.crit,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _error!,
                      style: const TextStyle(
                        fontSize: 12,
                        height: 1.4,
                        color: AppColors.critText,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 20),
          FilledButton(
            onPressed: _canSubmit ? _login : null,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
            child: _busy
                ? const SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppColors.onPrimary,
                    ),
                  )
                : const Text('登录'),
          ),
          const SizedBox(height: 6),
          Center(
            child: TextButton(
              onPressed: () => setState(() => _showServer = !_showServer),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.dns_outlined, size: 15),
                  const SizedBox(width: 6),
                  Flexible(
                      child: Text(
                    _showServer ? '收起服务器设置' : _hostLabel,
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                  )),
                  Icon(
                    _showServer ? Icons.expand_less : Icons.expand_more,
                    size: 16,
                  ),
                ],
              ),
            ),
          ),
          if (_showServer) ...[
            const SizedBox(height: 4),
            TextField(
              controller: _baseController,
              enabled: !_busy,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: '服务器地址',
                hintText: 'https://wenheblue.cn',
                prefixIcon: Icon(Icons.link_outlined, size: 20),
                helperMaxLines: 3,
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
                    helperMaxLines: 3,
                    helperText: '主机:端口，留空直连。仅用于消息与文件。',
                    prefixIcon: Icon(Icons.lan_outlined))),
          ],
          const SizedBox(height: 6),
          const Text('还没有账号？请先在网站注册',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: AppColors.slate500)),
        ],
      ),
    );
  }
}
