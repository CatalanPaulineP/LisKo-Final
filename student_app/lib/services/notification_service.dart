// ==============================================================================
// Lisko Mobile Safety Application — Notification Service
// File: lib/services/notification_service.dart
//
// Manages all system notification channels and alarm intents.
//
// Response Routing Architecture:
//   When the user taps an action button on the alarm notification (whether the
//   app is foregrounded, backgrounded, or terminated), the response flows through:
//
//   Foreground / Resumed:
//     onDidReceiveNotificationResponse → _handleNotificationResponse()
//       → NotificationService.onActionReceived (registered by HomeScreenState)
//
//   App Killed (terminated):
//     onDidReceiveBackgroundNotificationResponse → notificationBackgroundResponseHandler()
//       (top-level @pragma function in main.dart)
//       → SharedPreferences stores 'pending_notification_action'
//       → LaunchGate reads & dispatches on next app boot
// ==============================================================================

import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui';
import 'package:flutter/widgets.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;
import 'cor_parser_service.dart';
import 'local_storage_service.dart';

// ---------------------------------------------------------------------------
// Notification action ID constants
// ---------------------------------------------------------------------------
const String kNotifActionSafe = 'safe_id';
const String kNotifActionExtend = 'delay_id';
const String kNotifActionSos = 'sos_id';
const String kNotifActionStartCommute = 'start_commute_id';
const String kNotifActionNoClass = 'no_class_id';
const String kNotifActionSetupTrip = 'setup_trip_id';

// ---------------------------------------------------------------------------
// Background notification response handler (app fully terminated or in background).
// ---------------------------------------------------------------------------
@pragma('vm:entry-point')
void notificationBackgroundResponseHandler(
  NotificationResponse response,
) async {
  String actionId = response.actionId ?? response.payload ?? '';

  // If Start Commute button was pressed, prefer the destination-aware payload (commute:Campus/Home)
  if (response.actionId == kNotifActionStartCommute &&
      response.payload != null &&
      response.payload!.startsWith('commute:')) {
    actionId = response.payload!;
  }

  if (actionId.isEmpty) return;
  debugPrint('[NotificationService-BG] Action tapped: "$actionId"');

  WidgetsFlutterBinding.ensureInitialized();
  try { await Firebase.initializeApp(); } catch (_) {}

  try {
    final bgService = FlutterBackgroundService();
    final isRunning = await bgService.isRunning();

    if (isRunning) {
      debugPrint('[NotificationService-BG] BackgroundService is running. Invoking notificationAction directly without saving pending action.');
      bgService.invoke('notificationAction', {'actionId': actionId});
    } else {
      debugPrint('[NotificationService-BG] BackgroundService is NOT running. Saving pending action "$actionId" and starting service.');
      final storage = const LocalStorageService();
      await storage.savePendingAction(actionId);
      await bgService.startService();
    }
  } catch (e) {
    debugPrint('[NotificationService-BG] FlutterBackgroundService wake error: $e');
  }

  final sendPort = IsolateNameServer.lookupPortByName('lisko_notif_port');
  if (sendPort != null) {
    sendPort.send(actionId);
  }
}

class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  static NotificationService get instance => _instance;
  NotificationService._internal();

  final FlutterLocalNotificationsPlugin _flutterLocalNotificationsPlugin =
      FlutterLocalNotificationsPlugin();

  // ---------------------------------------------------------------------------
  // Static callback — registered by HomeScreenState.initState(),
  // cleared in HomeScreenState.dispose().
  //
  // This lets the notification response reach the live widget without a
  // GlobalKey or a third-party state manager.
  // ---------------------------------------------------------------------------
  static void Function(String actionId)? onActionReceived;
  static ReceivePort? _receivePort;

  /// Internal response router: called for foreground and background-resumed taps.
  static void _handleNotificationResponse(NotificationResponse response) async {
    String actionId = response.actionId ?? response.payload ?? '';

    // If Start Commute button was pressed, prefer the destination-aware payload (commute:Campus/Home)
    if (response.actionId == kNotifActionStartCommute &&
        response.payload != null &&
        response.payload!.startsWith('commute:')) {
      actionId = response.payload!;
    }

    debugPrint(
      '[NotificationService] Response received - actionId: "$actionId"',
    );
    if (actionId.isEmpty) return;

    if (actionId == kNotifActionSafe) {
      final data = await const LocalStorageService().readActiveTrip();
      final isActive = (data != null && data['isActive'] == true);
      if (!isActive) {
        debugPrint('[LisKo-Action] ignoring stale safe_id because trip is inactive');
        return;
      }
    }

    onActionReceived?.call(actionId);
  }

  // ---------------------------------------------------------------------------
  // Initialization
  // ---------------------------------------------------------------------------

  Future<void> initialize() async {
    if (_isTestEnvironment) return;
    tz.initializeTimeZones();
    // Setup IsolateNameServer port to listen to the background isolate
    _receivePort ??= ReceivePort();
    IsolateNameServer.removePortNameMapping('lisko_notif_port');
    IsolateNameServer.registerPortWithName(
      _receivePort!.sendPort,
      'lisko_notif_port',
    );
    _receivePort!.listen((message) {
      if (message is String) {
        onActionReceived?.call(message);
      }
    });

    const AndroidInitializationSettings initializationSettingsAndroid =
        AndroidInitializationSettings('@mipmap/ic_launcher');
    const InitializationSettings initializationSettings =
        InitializationSettings(android: initializationSettingsAndroid);

    await _flutterLocalNotificationsPlugin.initialize(
      settings: initializationSettings,
      // Foreground and background-resumed taps → static callback.
      onDidReceiveNotificationResponse: _handleNotificationResponse,
      // App-killed taps → top-level @pragma function defined in main.dart.
      onDidReceiveBackgroundNotificationResponse:
          notificationBackgroundResponseHandler,
    );

    // Foreground service channel
    const AndroidNotificationChannel foregroundChannel = AndroidNotificationChannel(
      'lisko_foreground',
      'LisKo Background Service',
      description: 'Lisko background monitoring service',
      importance: Importance.low,
    );
    await _flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(foregroundChannel);

    // Low-priority persistent channel for active trip countdown bar.
    const AndroidNotificationChannel tripChannel = AndroidNotificationChannel(
      'lisko_trip_channel',
      'Lisko Trip Monitoring',
      description: 'Ongoing background monitoring for your active travel.',
      importance: Importance.low,
    );
    await _flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(tripChannel);


    // Max-priority alarm channel (Sound & Vibrate) - high importance for heads-up presentation.
    const AndroidNotificationChannel alarmChannelSound = AndroidNotificationChannel(
      'lisko_alarm_channel_v2',
      'LisKo Travel Reminder',
      description: 'Arrival reminders and travel safety confirmation with sound',
      importance: Importance.max,
      enableVibration: false,
      playSound: true,
      showBadge: true,
    );
    await _flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(alarmChannelSound);

    // Max-priority alarm channel (Vibration Only) - high importance for heads-up presentation without sound.
    const AndroidNotificationChannel alarmChannelVibrate = AndroidNotificationChannel(
      'lisko_alarm_vibrate_v1',
      'LisKo Travel Reminder (Vibration Only)',
      description: 'Arrival reminders and travel safety confirmation without sound',
      importance: Importance.max,
      enableVibration: false,
      playSound: false,
      showBadge: true,
    );
    await _flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(alarmChannelVibrate);
  }

  /// Dedicated background-safe initialization method for the BackgroundService isolate.
  /// Initializes local notifications plugin and creates channels WITHOUT registering
  /// UI action callbacks, IsolateNameServer mappings, or background response handlers.
  Future<void> initializeForBackgroundService() async {
    if (_isTestEnvironment) return;

    tz.initializeTimeZones();

    const AndroidInitializationSettings initializationSettingsAndroid =
        AndroidInitializationSettings('@mipmap/ic_launcher');
    const InitializationSettings initializationSettings =
        InitializationSettings(android: initializationSettingsAndroid);

    await _flutterLocalNotificationsPlugin.initialize(
      settings: initializationSettings,
    );

    // Foreground service channel
    const AndroidNotificationChannel foregroundChannel = AndroidNotificationChannel(
      'lisko_foreground',
      'LisKo Background Service',
      description: 'Lisko background monitoring service',
      importance: Importance.low,
    );
    await _flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(foregroundChannel);

    // Low-priority persistent channel for active trip countdown bar.
    const AndroidNotificationChannel tripChannel = AndroidNotificationChannel(
      'lisko_trip_channel',
      'Lisko Trip Monitoring',
      description: 'Ongoing background monitoring for your active travel.',
      importance: Importance.low,
    );
    await _flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(tripChannel);

    // Max-priority alarm channel (Sound & Vibrate)
    const AndroidNotificationChannel alarmChannelSound = AndroidNotificationChannel(
      'lisko_alarm_channel_v2',
      'LisKo Travel Reminder',
      description: 'Arrival reminders and travel safety confirmation with sound',
      importance: Importance.max,
      enableVibration: false,
      playSound: true,
      showBadge: true,
    );
    await _flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(alarmChannelSound);

    // Max-priority alarm channel (Vibration Only)
    const AndroidNotificationChannel alarmChannelVibrate = AndroidNotificationChannel(
      'lisko_alarm_vibrate_v1',
      'LisKo Travel Reminder (Vibration Only)',
      description: 'Arrival reminders and travel safety confirmation without sound',
      importance: Importance.max,
      enableVibration: false,
      playSound: false,
      showBadge: true,
    );
    await _flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(alarmChannelVibrate);

    debugPrint('[LisKo-Notif889] background notification init complete');
  }

  bool get _isTestEnvironment {
    final binding = WidgetsBinding.instance.runtimeType.toString();
    return binding.contains('TestWidgetsFlutterBinding') ||
        binding.contains('AutomatedTestWidgetsFlutterBinding');
  }

  // ---------------------------------------------------------------------------
  // Notification display methods
  // ---------------------------------------------------------------------------

  Future<void> showPersistentTripNotification(
    String destination,
    String remainingTime, {
    int? expectedArrivalAtMs,
  }) async {
    if (_isTestEnvironment) return;
    final title = 'Lisko: Active Travel Timer';
    final content = 'Heading to $destination';

    try {
      final bgService = FlutterBackgroundService();
      if (await bgService.isRunning()) {
        bgService.invoke('updateNotification', {
          'title': title,
          'content': content,
          'expectedArrivalAtMs': expectedArrivalAtMs,
        });
      }
    } catch (_) {}
  }

  Future<void> showTimeoutAlarm(String destination) async {
    if (_isTestEnvironment) return;
    final alertMode = await const LocalStorageService().readAlertMode();
    final bool playSound = (alertMode == 'Sounds & Vibrate');
    final String channelId = playSound ? 'lisko_alarm_channel_v2' : 'lisko_alarm_vibrate_v1';

    final AndroidNotificationDetails details = AndroidNotificationDetails(
      channelId,
      'LisKo Travel Reminder',
      channelDescription: 'Arrival reminders and travel safety confirmation',
      importance: Importance.max,
      priority: Priority.max,
      visibility: NotificationVisibility.public,
      category: AndroidNotificationCategory.alarm,
      ongoing: false,
      autoCancel: false,
      enableVibration: false,
      playSound: playSound,
      styleInformation: BigTextStyleInformation(
        'Estimated travel time to $destination has ended. Please confirm your safety.',
      ),
      actions: const <AndroidNotificationAction>[
        AndroidNotificationAction(
          kNotifActionSafe,
          "I'm Safe",
          showsUserInterface: false,
          cancelNotification: true,
        ),
        AndroidNotificationAction(
          kNotifActionExtend,
          '+10 mins',
          showsUserInterface: false,
          cancelNotification: true,
        ),
        AndroidNotificationAction(
          kNotifActionSos,
          'Send SOS',
          showsUserInterface: false,
          cancelNotification: true,
        ),
      ],
    );
    await _flutterLocalNotificationsPlugin.show(
      id: 999,
      title: "OVERDUE ALERT",
      body: 'Estimated travel time to $destination has ended.',
      notificationDetails: NotificationDetails(android: details),
    );
  }

  Future<void> showArrivalAlarm(String destination) async {
    if (_isTestEnvironment) return;
    final alertMode = await const LocalStorageService().readAlertMode();
    final bool playSound = (alertMode == 'Sounds & Vibrate');
    final String channelId = playSound ? 'lisko_alarm_channel_v2' : 'lisko_alarm_vibrate_v1';

    final AndroidNotificationDetails details = AndroidNotificationDetails(
      channelId,
      'LisKo Travel Reminder',
      channelDescription: 'Arrival reminders and travel safety confirmation',
      importance: Importance.max,
      priority: Priority.max,
      visibility: NotificationVisibility.public,
      category: AndroidNotificationCategory.alarm,
      ongoing: false,
      autoCancel: false,
      enableVibration: false,
      playSound: playSound,
      styleInformation: BigTextStyleInformation(
        'Did you arrive safely at $destination?',
      ),
      actions: const <AndroidNotificationAction>[
        AndroidNotificationAction(
          kNotifActionSafe,
          "I'm Safe",
          showsUserInterface: false,
          cancelNotification: true,
        ),
        AndroidNotificationAction(
          kNotifActionSos,
          'Need Help',
          showsUserInterface: false,
          cancelNotification: true,
        ),
      ],
    );
    await _flutterLocalNotificationsPlugin.show(
      id: 999,
      title: 'LisKo Travel Reminder',
      body: 'Did you arrive safely at $destination?',
      notificationDetails: NotificationDetails(android: details),
    );
  }

  Future<void> showEmergencySentNotification(
    List<String> dispatchedTo, {
    bool permissionDenied = false,
    bool isManualSos = false,
  }) async {
    if (_isTestEnvironment) return;
    final alertMode = await const LocalStorageService().readAlertMode();
    final bool playSound = (alertMode == 'Sounds & Vibrate');
    final String channelId = playSound ? 'lisko_alarm_channel_v2' : 'lisko_alarm_vibrate_v1';

    final AndroidNotificationDetails details = AndroidNotificationDetails(
      channelId,
      'LisKo Travel Reminder',
      channelDescription: 'Arrival reminders and travel safety confirmation',
      importance: Importance.max,
      priority: Priority.high,
      playSound: playSound,
    );

    if (permissionDenied) {
      await _flutterLocalNotificationsPlugin.show(
        id: 1000,
        title: 'EMERGENCY SMS FAILED',
        body:
            'SMS permission was denied. Could not dispatch offline emergency alerts to your contacts.',
        notificationDetails: NotificationDetails(android: details),
      );
      return;
    }

    if (dispatchedTo.isEmpty) {
      await _flutterLocalNotificationsPlugin.show(
        id: 1000,
        title: 'EMERGENCY SMS FAILED',
        body:
            'Could not send SMS to any trusted contacts. Please check your signal or add valid contacts.',
        notificationDetails: NotificationDetails(android: details),
      );
      return;
    }

    final body = isManualSos
        ? 'EMERGENCY SMS SENT - student clicked the sos button for help.'
        : 'EMERGENCY SMS SENT - No response detected. Emergency SMS with live location broadcasted to trusted contacts.';

    await _flutterLocalNotificationsPlugin.show(
      id: 1000,
      title: 'EMERGENCY SMS SENT',
      body: body,
      notificationDetails: NotificationDetails(android: details),
    );
  }

  // ---------------------------------------------------------------------------
  // Cancellation
  // ---------------------------------------------------------------------------

  Future<void> cancelPersistentTripNotification() async {
    if (_isTestEnvironment) return;
    debugPrint('[LisKo-BG-Diag] cancelPersistentTripNotification(888) called');
    await _flutterLocalNotificationsPlugin.cancel(id: 888);
  }

  Future<void> cancelArrivalAlarm() async {
    if (_isTestEnvironment) return;
    await _flutterLocalNotificationsPlugin.cancel(id: 999);
  }

  Future<void> showSimpleTestNotification() async {
    final alertMode = await const LocalStorageService().readAlertMode();
    final bool playSound = (alertMode == 'Sounds & Vibrate');
    final String channelId = playSound ? 'lisko_alarm_channel_v2' : 'lisko_alarm_vibrate_v1';

    final AndroidNotificationDetails details = AndroidNotificationDetails(
      channelId,
      'LisKo Travel Reminder',
      channelDescription: 'Arrival reminders and travel safety confirmation',
      importance: Importance.max,
      priority: Priority.max,
      ongoing: true,
      autoCancel: false,
      enableVibration: true,
      vibrationPattern: Int64List.fromList([
        0,
        1000,
        500,
        1000,
        500,
        1000,
        500,
        1000,
      ]),
      playSound: playSound,
    );
    await _flutterLocalNotificationsPlugin.show(
      id: 9999,
      title: 'LisKo Heads-Up Test',
      body: 'This is a simple high-priority notification test.',
      notificationDetails: NotificationDetails(android: details),
    );
  }

  Future<void> showCommuteSuggestion({
    required String title,
    required String body,
    required String payload,
    String actionLabel = 'Start Commute Now',
    String actionId = kNotifActionStartCommute,
  }) async {
    if (_isTestEnvironment) return;

    final AndroidNotificationDetails androidDetails = AndroidNotificationDetails(
      'lisko_commute_reminders',
      'Commute Reminders',
      channelDescription: 'Reminders to start a trip based on your class schedule',
      importance: Importance.high,
      priority: Priority.high,
      actions: [
        AndroidNotificationAction(
          actionId,
          actionLabel,
          showsUserInterface: true,
        ),
        AndroidNotificationAction(
          kNotifActionNoClass,
          'No Class Today',
          showsUserInterface: false,
          cancelNotification: true,
        ),
      ],
    );

    await _flutterLocalNotificationsPlugin.show(
      id: 3000, // Reuse same ID for suggestions to avoid spamming
      title: title,
      body: body,
      notificationDetails: NotificationDetails(android: androidDetails),
      payload: payload,
    );
  }

  // ---------------------------------------------------------------------------
  // Zoned Schedule Commute Reminders
  // ---------------------------------------------------------------------------

  Future<void> scheduleCommuteNotifications(List<DailySchedule> schedule) async {
    if (_isTestEnvironment) return;

    // Clear existing commute schedules
    // ids 2000-2007: morning
    // ids 2008-2015: evening
    // ids 2016-2023: reminder
    for (int i = 0; i < 24; i++) {
      await _flutterLocalNotificationsPlugin.cancel(id: 2000 + i);
    }

    for (var daySchedule in schedule) {
      if (daySchedule.isOffDay ||
          daySchedule.startTime == null ||
          daySchedule.endTime == null) {
        continue;
      }

      final dayOfWeek = _getDayOfWeek(daySchedule.day);
      if (dayOfWeek == null) {
        continue;
      }

      // 1. Morning Commute Suggestion (60 mins before first class)
      final morningTime = _getTime(daySchedule.startTime!).subtract(
        const Duration(minutes: 60),
      );
      await _scheduleZoned(
        id: 2000 + dayOfWeek,
        title: 'Morning Commute',
        body: 'Your first class starts at ${daySchedule.startTime}. Start your trip now?',
        day: dayOfWeek,
        time: morningTime,
        payload: 'commute:Campus',
      );

      // 2. Evening Commute Suggestion (15 mins after last class)
      final eveningTime = _getTime(daySchedule.endTime!).add(
        const Duration(minutes: 15),
      );
      await _scheduleZoned(
        id: 2008 + dayOfWeek,
        title: 'Going Home?',
        body: 'Your classes have ended. Start your trip home?',
        day: dayOfWeek,
        time: eveningTime,
        payload: 'commute:Home',
      );

      // 3. Class Starting Soon / Active Class Reminder
      final classTime = _getTime(daySchedule.startTime!);
      await _scheduleZoned(
        id: 2016 + dayOfWeek,
        title: 'Class Started',
        body: 'Your ${daySchedule.day} class window (${daySchedule.startTime} - ${daySchedule.endTime}) is now active.',
        day: dayOfWeek,
        time: classTime,
        payload: 'class_reminder',
        actionLabel: 'Setup Trip',
        actionId: kNotifActionSetupTrip,
      );
    }
  }

  Future<void> _scheduleZoned({
    required int id,
    required String title,
    required String body,
    required int day,
    required DateTime time,
    required String payload,
    String actionLabel = 'Start Commute Now',
    String actionId = kNotifActionStartCommute,
  }) async {
    final AndroidNotificationDetails androidDetails = AndroidNotificationDetails(
      'lisko_commute_reminders',
      'Commute Reminders',
      channelDescription: 'Reminders to start a trip based on your class schedule',
      importance: Importance.high,
      priority: Priority.high,
      actions: [
        AndroidNotificationAction(
          actionId,
          actionLabel,
          showsUserInterface: true,
        ),
        AndroidNotificationAction(
          kNotifActionNoClass,
          'No Class Today',
          showsUserInterface: false,
          cancelNotification: true,
        ),
      ],
    );

    await _flutterLocalNotificationsPlugin.zonedSchedule(
      id: id,
      title: title,
      body: body,
      scheduledDate: _nextInstanceOfDayTime(day, time),
      notificationDetails: NotificationDetails(android: androidDetails),
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      matchDateTimeComponents: DateTimeComponents.dayOfWeekAndTime,
      payload: payload,
    );
  }

  tz.TZDateTime _nextInstanceOfDayTime(int day, DateTime time) {
    tz.TZDateTime scheduledDate = _nextInstanceOfTime(time);
    while (scheduledDate.weekday != day) {
      scheduledDate = scheduledDate.add(const Duration(days: 1));
    }

    // Ensure we never fire immediately if the calculated time is now or in the past
    final now = tz.TZDateTime.now(tz.local);
    if (!scheduledDate.isAfter(now)) {
      scheduledDate = scheduledDate.add(const Duration(days: 7));
    }

    return scheduledDate;
  }

  tz.TZDateTime _nextInstanceOfTime(DateTime time) {
    final tz.TZDateTime now = tz.TZDateTime.now(tz.local);
    tz.TZDateTime scheduledDate = tz.TZDateTime(
      tz.local,
      now.year,
      now.month,
      now.day,
      time.hour,
      time.minute,
    );
    if (scheduledDate.isBefore(now)) {
      scheduledDate = scheduledDate.add(const Duration(days: 1));
    }
    return scheduledDate;
  }

  DateTime _getTime(String h24) {
    final parts = h24.split(':');
    return DateTime(2024, 1, 1, int.parse(parts[0]), int.parse(parts[1]));
  }

  int? _getDayOfWeek(String day) {
    switch (day) {
      case 'Mon':
        return DateTime.monday;
      case 'Tue':
        return DateTime.tuesday;
      case 'Wed':
        return DateTime.wednesday;
      case 'Thu':
        return DateTime.thursday;
      case 'Fri':
        return DateTime.friday;
      case 'Sat':
        return DateTime.saturday;
      case 'Sun':
        return DateTime.sunday;
      default:
        return null;
    }
  }
}
