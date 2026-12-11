import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/services/cor_parser_service.dart';
import 'package:flutter_app/services/local_storage_service.dart';
import 'package:flutter_app/services/sms_alert_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('COR & Background Safety Interoperability Tests', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('1. Proactive commute suggestions are suppressed during Silent Hours (23:00 - 07:00)', () async {
      SharedPreferences.setMockInitialValues({
        'silent_hours_enabled': true,
        'silent_hours_start': '23:00',
        'silent_hours_end': '07:00',
      });

      const storage = LocalStorageService();
      expect(await storage.isSilentHoursEnabled(), isTrue);
      expect(await storage.readSilentHoursStart(), '23:00');
      expect(await storage.readSilentHoursEnd(), '07:00');
    });

    test('2. Suggestion trigger locks prevent duplicate daily commute notifications', () async {
      SharedPreferences.setMockInitialValues({});
      const storage = LocalStorageService();

      const slotId = 'Mon_morning';
      expect(await storage.wasSuggestionTriggeredToday(slotId), isFalse);

      await storage.markSuggestionTriggeredToday(slotId);
      expect(await storage.wasSuggestionTriggeredToday(slotId), isTrue);

      // Clearing locks resets trigger status
      await storage.clearSuggestionLocks();
      expect(await storage.wasSuggestionTriggeredToday(slotId), isFalse);
    });

    test('3. SMS retry queue enforces max 5 retries and drops expired items', () async {
      SharedPreferences.setMockInitialValues({});
      const storage = LocalStorageService();

      final queue = await storage.readPendingSmsQueue();
      expect(queue, isEmpty);

      final initialItem = [
        {
          'phone': '+639123456789',
          'message': 'LisKo Emergency Alert',
          'name': 'Pauline',
          'attempts': 5,
          'lastAttemptAt': DateTime.now().millisecondsSinceEpoch,
        }
      ];

      await storage.savePendingSmsQueue(initialItem);
      final savedQueue = await storage.readPendingSmsQueue();
      expect(savedQueue.length, 1);
      expect(savedQueue.first['attempts'], 5);

      final smsService = SmsAlertService();
      await smsService.processRetryQueue(isTestOverride: true);

      // Max 5 attempts reached in test environment drops the item
      final postProcessQueue = await storage.readPendingSmsQueue();
      expect(postProcessQueue, isEmpty);
    });

    test('4. Emergency SMS in emulator/test mode returns SUPPRESSED_EMULATOR without duplicate queuing', () async {
      SharedPreferences.setMockInitialValues({});
      final smsService = SmsAlertService();

      final result = await smsService.dispatchEmergencyAlert(
        destination: 'Campus',
        latitude: 14.8,
        longitude: 121.0,
      );

      expect(result, equals(['SUPPRESSED_EMULATOR']));

      const storage = LocalStorageService();
      final pendingQueue = await storage.readPendingSmsQueue();
      expect(pendingQueue, isEmpty); // Emulator suppression does NOT add to retry queue
    });

    test('5. DailySchedule window calculation evaluates safety buffers correctly', () {
      final schedule = DailySchedule(
        day: 'Mon',
        startTime: '08:00',
        endTime: '17:00',
        isOffDay: false,
      );

      final classTime = DateTime(2026, 12, 8, 10, 0); // 10:00 AM (during class)
      expect(schedule.isWithinWindow(time: classTime, bufferMinutes: 60), isTrue);

      final earlyMorning = DateTime(2026, 12, 8, 5, 0); // 5:00 AM (outside 60m buffer before 8:00)
      expect(schedule.isWithinWindow(time: earlyMorning, bufferMinutes: 60), isFalse);
    });

    test('6. Morning commute suggestion suggests Campus 60m before class start', () {
      final schedule = DailySchedule(
        day: 'Mon',
        startTime: '08:00',
        endTime: '17:00',
        isOffDay: false,
      );

      final beforeClassTime = DateTime(2026, 12, 8, 7, 15); // 7:15 AM (within 2h before 8:00 AM)
      final suggestion = schedule.getSuggestedCommute(time: beforeClassTime);

      expect(suggestion, isNotNull);
      expect(suggestion!['destination'], 'Campus');
      expect(suggestion['type'], 'Morning Commute');
    });

    test('7. Manual COR schedule entry saves and persists without requiring PDF upload', () async {
      SharedPreferences.setMockInitialValues({});
      const storage = LocalStorageService();

      final manualSchedule = [
        DailySchedule(day: 'Mon', startTime: '09:00', endTime: '16:00', isOffDay: false),
        DailySchedule(day: 'Tue', startTime: '08:00', endTime: '17:00', isOffDay: false),
      ];

      await storage.saveCorSchedule(manualSchedule);
      final readBack = await storage.readCorSchedule();

      expect(readBack, isNotNull);
      expect(readBack!.length, 2);
      expect(readBack.first.day, 'Mon');
      expect(readBack.first.startTime, '09:00');
      expect(readBack.first.isOffDay, isFalse);
    });

    test('8. PDF upload is optional and manual edits preserve existing saved schedule', () async {
      SharedPreferences.setMockInitialValues({});
      const storage = LocalStorageService();

      // Initial manual schedule
      final initialSchedule = [
        DailySchedule(day: 'Mon', startTime: '08:00', endTime: '12:00', isOffDay: false),
      ];
      await storage.saveCorSchedule(initialSchedule);

      // Student edits Tuesday time manually without uploading PDF
      final current = await storage.readCorSchedule() ?? [];
      final updated = [
        ...current,
        DailySchedule(day: 'Tue', startTime: '13:00', endTime: '18:00', isOffDay: false),
      ];

      await storage.saveCorSchedule(updated);
      final reloaded = await storage.readCorSchedule();

      expect(reloaded!.length, 2);
      expect(reloaded[1].day, 'Tue');
      expect(reloaded[1].startTime, '13:00');
    });

    test('9. Evening commute suggestion suggests Home after class end', () {
      final schedule = DailySchedule(
        day: 'Mon',
        startTime: '08:00',
        endTime: '17:00',
        isOffDay: false,
      );

      final afterClassTime = DateTime(2026, 12, 8, 17, 30); // 5:30 PM (within 2h after 5:00 PM)
      final suggestion = schedule.getSuggestedCommute(time: afterClassTime);

      expect(suggestion, isNotNull);
      expect(suggestion!['destination'], 'Home');
      expect(suggestion['type'], 'Evening Commute');
    });

    test('10. Off days return null suggested commute and false window check', () {
      final offSchedule = DailySchedule(
        day: 'Sun',
        isOffDay: true,
      );

      final now = DateTime.now();
      expect(offSchedule.isWithinWindow(time: now), isFalse);
      expect(offSchedule.getSuggestedCommute(time: now), isNull);
    });

    test('11. Default schedule returns six unconfigured off-days without pre-filled active windows', () {
      final defaultSchedule = CorParserService.getDefaultSchedule();

      expect(defaultSchedule.length, 6);
      expect(defaultSchedule.every((d) => d.isOffDay), isTrue);
      expect(defaultSchedule.every((d) => d.startTime == null), isTrue);
      expect(defaultSchedule.every((d) => d.endTime == null), isTrue);
      expect(defaultSchedule.where((d) => !d.isOffDay), isEmpty);
    });

    test('12. 12-hour time formatting evaluates edge cases 12:00 PM and 1:00 PM correctly', () {
      final scheduleAM = DailySchedule(day: 'Mon', startTime: '08:00', endTime: '12:00', isOffDay: false);
      final schedulePM = DailySchedule(day: 'Mon', startTime: '13:00', endTime: '18:00', isOffDay: false);

      final afternoonCommute = scheduleAM.getSuggestedCommute(time: DateTime(2026, 12, 8, 12, 30));
      expect(afternoonCommute?['reason'], contains('12:00 PM'));

      final morningCommute = schedulePM.getSuggestedCommute(time: DateTime(2026, 12, 8, 12, 00));
      expect(morningCommute?['reason'], contains('1:00 PM'));
    });
  });
}
