import 'dart:io' show Platform;

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Notification service: FCM (mobile) + dedup event_id + upsert device_tokens.
///
/// Alur S0:
/// - register token FCM → upsert `device_tokens` (user_id, platform, token)
/// - pesan masuk → cek event_id di daftar dedup (persist via shared_preferences)
/// - event baru → tampilkan local notification
class NotificationService {
  static const String _dedupKey = 'tasku_seen_event_ids';
  static const int _dedupMax = 500;

  final FlutterLocalNotificationsPlugin _local = FlutterLocalNotificationsPlugin();
  final List<String> _seen = [];
  bool _initialized = false;

  Future<void> init({User? user}) async {
    if (_initialized) return;
    _initialized = true;

    const androidSettings = AndroidInitializationSettings('mipmap/ic_launcher');
    const iosSettings = DarwinInitializationSettings();
    await _local.initialize(
      settings: InitializationSettings(
        android: androidSettings,
        iOS: iosSettings,
      ),
    );

    // iOS permission
    await _local
        .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin>()
        ?.requestPermissions(alert: true, badge: true, sound: true);
    // Android 13+
    await _local
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();

    await _loadSeen();

    // Static streams (firebase_messaging v15+)
    FirebaseMessaging.onMessage.listen(_handle);
    FirebaseMessaging.onMessageOpenedApp.listen(_handle);

    // FCM registration → instance.onRegistered stream provides token
    FirebaseMessaging.instance.onRegistered.listen((token) {
      if (user != null && Supabase.instance.isInitialized) {
        _upsertToken(user, token);
      }
    });

    // Register (void) → token comes via onRegistered
    await FirebaseMessaging.instance.register();
  }

  Future<void> _upsertToken(User user, String token) async {
    final platform = Platform.isAndroid
        ? 'android'
        : Platform.isIOS
            ? 'ios'
            : 'web';
    await Supabase.instance.client.from('device_tokens').upsert({
      'user_id': user.id,
      'platform': platform,
      'token': token,
      'last_seen_at': DateTime.now().toIso8601String(),
    });
  }

  void _handle(RemoteMessage message) {
    final eventId =
        message.data['event_id'] ?? message.messageId;
    if (eventId == null || _seen.contains(eventId)) {
      return; // duplikat → discard (dedup oleh event_id sesuai kontrak S0)
    }
    _seen.add(eventId);
    if (_seen.length > _dedupMax) {
      _seen.removeRange(0, _seen.length - _dedupMax);
    }
    _persistSeen();

    final type = message.data['event_type'] ?? 'notification';
    final title = _prettify(type);
    final body = message.notification?.body ??
        message.data['body'] ??
        'Notifikasi baru dari Tasku';
    _local.show(
      id: 0,
      title: title,
      body: body,
      notificationDetails: const NotificationDetails(),
    );
  }

  static String _prettify(String type) =>
      type.replaceAll('_', ' ').toUpperCase();

  Future<void> _loadSeen() async {
    final prefs = await SharedPreferences.getInstance();
    _seen
      ..clear()
      ..addAll(prefs.getStringList(_dedupKey) ?? []);
  }

  Future<void> _persistSeen() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_dedupKey, _seen.toList());
  }
}
