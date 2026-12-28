import 'package:shared_preferences/shared_preferences.dart';

import 'config.dart';

class AuthStore {
  late SharedPreferences _prefs;

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
  }

  String get proxy => _prefs.getString('chat.proxy') ?? '';
  bool get alerts => _prefs.getBool('chat.alerts') ?? false;
  String get apnsToken => _prefs.getString('chat.apnsToken') ?? '';
  String get voipToken => _prefs.getString('chat.voipToken') ?? '';
  String get pushEnv => _prefs.getString('chat.pushEnv') ?? 'production';

  Future<void> setAlerts(bool enabled) async {
    await _prefs.setBool('chat.alerts', enabled);
  }

  Future<void> setPushToken({
    required String kind,
    required String token,
    required String environment,
  }) async {
    if (kind == 'apns') {
      await _prefs.setString('chat.apnsToken', token);
    } else if (kind == 'voip') {
      await _prefs.setString('chat.voipToken', token);
    }
    await _prefs.setString('chat.pushEnv', environment);
  }

  Future<void> setProxy(String value) async {
    await _prefs.setString('chat.proxy', value);
  }

  Future<void> setName(String value) async {
    await _prefs.setString('chat.myName', value);
  }

  String get token => _prefs.getString('chat.token') ?? '';
  String get baseUrl =>
      _prefs.getString('chat.baseUrl') ?? AppConfig.defaultBaseUrl;
  String get myPid => _prefs.getString('chat.myPid') ?? '';
  String get myName => _prefs.getString('chat.myName') ?? '';
  String get lastAccount => _prefs.getString('chat.lastAccount') ?? '';

  Future<void> saveLastAccount(String account) async {
    await _prefs.setString('chat.lastAccount', account);
  }

  Future<void> saveSession({
    required String token,
    required String pid,
    required String name,
    required String baseUrl,
  }) async {
    await _prefs.setString('chat.token', token);
    await _prefs.setString('chat.myPid', pid);
    await _prefs.setString('chat.myName', name);
    await _prefs.setString('chat.baseUrl', baseUrl);
  }

  Future<void> saveBaseUrl(String value) async {
    await _prefs.setString('chat.baseUrl', value);
  }

  Future<void> clear() async {
    await _prefs.remove('chat.token');
    await _prefs.remove('chat.myPid');
    await _prefs.remove('chat.myName');
  }
}
