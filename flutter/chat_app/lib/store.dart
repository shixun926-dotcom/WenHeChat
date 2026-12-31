import 'package:shared_preferences/shared_preferences.dart';

import 'config.dart';

class AuthStore {
  late SharedPreferences _prefs;

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
  }

  String get proxy => _prefs.getString('chat.proxy') ?? '';
  bool get alerts => _prefs.getBool('chat.alerts') ?? false;
  bool get bgKeepalive => _prefs.getBool('chat.bgKeepalive') ?? true;
  String get apnsToken => _prefs.getString('chat.apnsToken') ?? '';
  String get voipToken => _prefs.getString('chat.voipToken') ?? '';
  String get pushEnv => _prefs.getString('chat.pushEnv') ?? 'production';

  Future<void> setAlerts(bool enabled) async {
    await _prefs.setBool('chat.alerts', enabled);
  }

  Future<void> setBgKeepalive(bool enabled) async {
    await _prefs.setBool('chat.bgKeepalive', enabled);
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
  String get myAvatar => _prefs.getString('chat.myAvatar') ?? '';
  String get myBio => _prefs.getString('chat.myBio') ?? '';
  String get myGender => _prefs.getString('chat.myGender') ?? '';
  String get myRegion => _prefs.getString('chat.myRegion') ?? '';
  String get lastAccount => _prefs.getString('chat.lastAccount') ?? '';
  List<String> get recentEmojis =>
      _prefs.getStringList('chat.recentEmojis') ??
      const ['😘', '😷', '🥹', '🤭', '😳', '😏', '😭', '😡', '😁', '😄'];

  Future<void> recordRecentEmoji(String emoji) async {
    final next = [emoji, ...recentEmojis.where((e) => e != emoji)];
    await _prefs.setStringList(
        'chat.recentEmojis', next.length > 10 ? next.sublist(0, 10) : next);
  }

  Future<void> setAvatar(String value) async {
    await _prefs.setString('chat.myAvatar', value);
  }

  Future<void> saveProfileMeta({
    String? name,
    String? avatarUrl,
    String? bio,
    String? gender,
    String? region,
  }) async {
    if (name != null) await _prefs.setString('chat.myName', name);
    if (avatarUrl != null) await _prefs.setString('chat.myAvatar', avatarUrl);
    if (bio != null) await _prefs.setString('chat.myBio', bio);
    if (gender != null) await _prefs.setString('chat.myGender', gender);
    if (region != null) await _prefs.setString('chat.myRegion', region);
  }

  Future<void> saveLastAccount(String account) async {
    await _prefs.setString('chat.lastAccount', account);
  }

  Future<void> saveSession({
    required String token,
    required String pid,
    required String name,
    required String baseUrl,
    String? avatarUrl,
  }) async {
    await _prefs.setString('chat.token', token);
    await _prefs.setString('chat.myPid', pid);
    await _prefs.setString('chat.myName', name);
    await _prefs.setString('chat.baseUrl', baseUrl);
    if (avatarUrl != null) {
      await _prefs.setString('chat.myAvatar', avatarUrl);
    }
  }

  Future<void> saveBaseUrl(String value) async {
    await _prefs.setString('chat.baseUrl', value);
  }

  Future<void> clear() async {
    await _prefs.remove('chat.token');
    await _prefs.remove('chat.myPid');
    await _prefs.remove('chat.myName');
    await _prefs.remove('chat.myAvatar');
    await _prefs.remove('chat.myBio');
    await _prefs.remove('chat.myGender');
    await _prefs.remove('chat.myRegion');
  }
}
