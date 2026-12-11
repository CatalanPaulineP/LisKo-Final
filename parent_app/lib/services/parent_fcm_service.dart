import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:math';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum ParentNotificationType {
  emergencySos,
  emergencyTimeout,
  safeArrival,
  unknown,
}

@immutable
class ParentNotificationIntent {
  const ParentNotificationIntent({
    required this.type,
    required this.studentUid,
    this.caseId,
    this.eventId,
    this.tripId,
    this.rawType,
  });

  final ParentNotificationType type;
  final String studentUid;
  final String? caseId;
  final String? eventId;
  final String? tripId;
  final String? rawType;

  static ParentNotificationIntent? tryFromData(Map<String, dynamic> data) {
    final rawType = data['type'] as String?;
    final studentUid = (data['studentUid'] as String?)?.trim();
    if (studentUid == null || studentUid.isEmpty) return null;

    final caseId = (data['caseId'] as String?)?.trim();
    final eventId = (data['eventId'] as String?)?.trim();
    final tripId = (data['tripId'] as String?)?.trim();

    ParentNotificationType type = ParentNotificationType.unknown;
    if (rawType == 'student_emergency_sos') {
      type = ParentNotificationType.emergencySos;
    } else if (rawType == 'student_emergency_timeout') {
      type = ParentNotificationType.emergencyTimeout;
    } else if (rawType == 'student_safe_arrival') {
      type = ParentNotificationType.safeArrival;
    }

    return ParentNotificationIntent(
      type: type,
      studentUid: studentUid,
      caseId: caseId?.isNotEmpty == true ? caseId : null,
      eventId: eventId?.isNotEmpty == true ? eventId : null,
      tripId: tripId?.isNotEmpty == true ? tripId : null,
      rawType: rawType,
    );
  }
}

class ParentFcmService {
  ParentFcmService({
    FirebaseMessaging? messaging,
    FirebaseFunctions? functions,
    FlutterLocalNotificationsPlugin? localNotifications,
  })  : _messaging = messaging ?? FirebaseMessaging.instance,
        _functions = functions ?? FirebaseFunctions.instance,
        _localNotifications =
            localNotifications ?? FlutterLocalNotificationsPlugin();

  final FirebaseMessaging _messaging;
  final FirebaseFunctions _functions;
  final FlutterLocalNotificationsPlugin _localNotifications;

  static const _installationIdKey = 'lisko_parent_installation_id';
  static const _lastRegisteredTokenKey = 'lisko_parent_last_registered_token';
  static const _lastOwnershipGenKey = 'lisko_parent_ownership_gen';

  final Set<String> _seenTags = {};
  ParentNotificationIntent? _pendingIntent;
  void Function(ParentNotificationIntent intent)? _intentListener;
  StreamSubscription<RemoteMessage>? _onMessageSub;
  StreamSubscription<RemoteMessage>? _onMessageOpenedSub;
  StreamSubscription<String>? _onTokenRefreshSub;
  bool _isInitialized = false;

  ParentNotificationIntent? get pendingIntent => _pendingIntent;

  ParentNotificationIntent? consumePendingIntent() {
    final intent = _pendingIntent;
    _pendingIntent = null;
    return intent;
  }

  void setIntentListener(
      void Function(ParentNotificationIntent intent)? listener) {
    _intentListener = listener;
    if (listener != null && _pendingIntent != null) {
      final intent = _pendingIntent!;
      _pendingIntent = null;
      listener(intent);
    }
  }

  Future<String> getOrCreateInstallationId() async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(_installationIdKey);
    if (existing != null && existing.isNotEmpty) {
      return existing;
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final random = Random.secure();
    final r1 = random.nextInt(1000000).toString().padLeft(6, '0');
    final r2 = random.nextInt(1000000).toString().padLeft(6, '0');
    final newId = 'p_inst_${nowMs}_${r1}_$r2';
    await prefs.setString(_installationIdKey, newId);
    return newId;
  }

  Future<void> initializeSafely() async {
    if (_isInitialized) return;
    _isInitialized = true;

    try {
      // 1. Configure Android Local Notification Channels
      const androidEmergencyChannel = AndroidNotificationChannel(
        'lisko_student_emergency_v1',
        'Emergency Alerts',
        description: 'High priority alerts for student emergencies.',
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
      );

      const androidArrivalChannel = AndroidNotificationChannel(
        'lisko_student_arrival_v1',
        'Safe Arrival',
        description: 'Notifications when your linked student arrives safely.',
        importance: Importance.defaultImportance,
      );

      final androidPlugin =
          _localNotifications.resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      if (androidPlugin != null) {
        await androidPlugin.createNotificationChannel(androidEmergencyChannel);
        await androidPlugin.createNotificationChannel(androidArrivalChannel);
      }

      const initializationSettingsAndroid =
          AndroidInitializationSettings('@mipmap/ic_launcher');
      const initializationSettings = InitializationSettings(
        android: initializationSettingsAndroid,
      );

      await _localNotifications.initialize(
        settings: initializationSettings,
        onDidReceiveNotificationResponse: (response) {
          if (response.payload != null && response.payload!.isNotEmpty) {
            try {
              final Map<String, dynamic> data = jsonDecode(response.payload!);
              _handleDataPayload(data);
            } catch (e) {
              developer.log('Failed to parse local notification payload',
                  error: e);
            }
          }
        },
      );

      // 2. Request Notification Permission on Android 13+ / iOS
      await _messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );

      // 3. Register FCM Token with appRole: "parent"
      await registerToken();

      // 4. Token Refresh Listener
      // ignore: deprecated_member_use
      _onTokenRefreshSub = _messaging.onTokenRefresh.listen((newToken) async {
        await _handleTokenRefresh(newToken);
      });

      // 5. Foreground Message Listener
      _onMessageSub = FirebaseMessaging.onMessage.listen((message) async {
        await _handleForegroundMessage(message);
      });

      // 6. Background Message Tap Listener
      _onMessageOpenedSub =
          FirebaseMessaging.onMessageOpenedApp.listen((message) {
        _handleDataPayload(message.data);
      });

      // 7. Cold Start Message Handling
      final initialMessage = await _messaging.getInitialMessage();
      if (initialMessage != null) {
        _handleDataPayload(initialMessage.data);
      }
    } catch (e, st) {
      developer.log('ParentFcmService initialization error',
          error: e, stackTrace: st);
    }
  }

  Future<void> registerToken() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    try {
      // ignore: deprecated_member_use
      final token = await _messaging.getToken();
      if (token == null || token.isEmpty) return;

      final installId = await getOrCreateInstallationId();
      final callable = _functions.httpsCallable('registerFcmToken');

      final res = await callable.call<Map<String, dynamic>>({
        'token': token,
        'platform': 'android',
        'installationId': installId,
        'appRole': 'parent',
      });

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_lastRegisteredTokenKey, token);
      if (res.data['ownershipGeneration'] is int) {
        await prefs.setInt(
            _lastOwnershipGenKey, res.data['ownershipGeneration'] as int);
      }

      developer.log(
          'Parent FCM Token registered successfully (gen: ${res.data['ownershipGeneration']})');
    } catch (e, st) {
      developer.log('Failed to register Parent FCM token',
          error: e, stackTrace: st);
    }
  }

  Future<void> _handleTokenRefresh(String newToken) async {
    final prefs = await SharedPreferences.getInstance();
    final oldToken = prefs.getString(_lastRegisteredTokenKey);

    if (oldToken != null && oldToken.isNotEmpty && oldToken != newToken) {
      try {
        final unregisterCallable =
            _functions.httpsCallable('unregisterFcmToken');
        await unregisterCallable.call<Map<String, dynamic>>({'token': oldToken});
      } catch (e) {
        developer.log('Failed to unregister old FCM token on refresh', error: e);
      }
    }

    await registerToken();
  }

  Future<void> unregisterTokenOnSignOut() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final oldToken = prefs.getString(_lastRegisteredTokenKey);

      if (oldToken != null && oldToken.isNotEmpty) {
        final callable = _functions.httpsCallable('unregisterFcmToken');
        await callable.call<Map<String, dynamic>>({'token': oldToken});
        await prefs.remove(_lastRegisteredTokenKey);
        developer.log('Unregistered Parent FCM token on sign-out.');
      }
    } catch (e) {
      developer.log('Failed to unregister token on sign-out', error: e);
    }
  }

  Future<void> _handleForegroundMessage(RemoteMessage message) async {
    final data = message.data;
    final intent = ParentNotificationIntent.tryFromData(data);
    if (intent == null) return;

    final channelId = (intent.type == ParentNotificationType.safeArrival)
        ? 'lisko_student_arrival_v1'
        : 'lisko_student_emergency_v1';

    final notificationId = message.hashCode;

    await _localNotifications.show(
      id: notificationId,
      title: message.notification?.title ??
          (intent.type == ParentNotificationType.safeArrival
              ? 'Safe Arrival Confirmed'
              : 'Emergency Alert'),
      body: message.notification?.body ?? 'Open LisKo Parent to view update.',
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          channelId,
          intent.type == ParentNotificationType.safeArrival
              ? 'Safe Arrival'
              : 'Emergency Alerts',
          importance: intent.type == ParentNotificationType.safeArrival
              ? Importance.defaultImportance
              : Importance.max,
          priority: intent.type == ParentNotificationType.safeArrival
              ? Priority.defaultPriority
              : Priority.high,
          playSound: true,
          enableVibration: true,
        ),
      ),
      payload: jsonEncode(data),
    );
  }

  void _handleDataPayload(Map<String, dynamic> data) {
    final intent = ParentNotificationIntent.tryFromData(data);
    if (intent == null) return;

    // Deduplication tag check
    final tagKey =
        '${intent.rawType}_${intent.caseId ?? intent.tripId}_${intent.studentUid}';
    if (!_seenTags.add(tagKey)) {
      developer.log('Duplicate notification payload tap suppressed: $tagKey');
      return;
    }

    if (_intentListener != null) {
      _intentListener!(intent);
    } else {
      _pendingIntent = intent;
    }
  }

  void dispose() {
    _onMessageSub?.cancel();
    _onMessageOpenedSub?.cancel();
    _onTokenRefreshSub?.cancel();
    _intentListener = null;
    _isInitialized = false;
  }
}
