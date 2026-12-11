import 'dart:developer' as developer;
import 'package:timezone/timezone.dart' as tz;
import 'cor_parser_service.dart';

class ScheduleDiagnostics {
  static void logNextScheduledInstances(List<DailySchedule> schedule) {
    developer.log('=== LisKo Schedule Diagnostics ===');
    final now = tz.TZDateTime.now(tz.local);
    developer.log('Current System Time: ${now.toString()}');

    for (var daySchedule in schedule) {
      if (daySchedule.isOffDay || daySchedule.startTime == null) continue;

      final dayOfWeek = _getDayOfWeek(daySchedule.day);
      if (dayOfWeek == null) continue;

      // Logic check for Morning Commute (60m before)
      final morningTime = _getTime(daySchedule.startTime!).subtract(const Duration(minutes: 60));
      final nextMorning = _calculateNextInstance(dayOfWeek, morningTime);
      
      developer.log('Day: ${daySchedule.day}');
      developer.log('  Class Start: ${daySchedule.startTime}');
      developer.log('  Morning Suggestion Trigger: ${nextMorning.toString()}');
      
      if (daySchedule.endTime != null) {
        final eveningTime = _getTime(daySchedule.endTime!).add(const Duration(minutes: 15));
        final nextEvening = _calculateNextInstance(dayOfWeek, eveningTime);
        developer.log('  Evening Suggestion Trigger: ${nextEvening.toString()}');
      }
    }
    developer.log('==================================');
  }

  static tz.TZDateTime _calculateNextInstance(int day, DateTime time) {
    // This replicates the logic in NotificationService._nextInstanceOfDayTime
    tz.TZDateTime now = tz.TZDateTime.now(tz.local);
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

    while (scheduledDate.weekday != day) {
      scheduledDate = scheduledDate.add(const Duration(days: 1));
    }

    // Ensure we never fire immediately if the calculated time is now or in the past
    if (!scheduledDate.isAfter(now)) {
      scheduledDate = scheduledDate.add(const Duration(days: 7));
    }

    return scheduledDate;
  }

  static DateTime _getTime(String h24) {
    final parts = h24.split(':');
    return DateTime(2024, 1, 1, int.parse(parts[0]), int.parse(parts[1]));
  }

  static int? _getDayOfWeek(String day) {
    switch (day) {
      case 'Mon': return 1;
      case 'Tue': return 2;
      case 'Wed': return 3;
      case 'Thu': return 4;
      case 'Fri': return 5;
      case 'Sat': return 6;
      case 'Sun': return 7;
      default: return null;
    }
  }
}
