import 'dart:async';
import 'dart:developer' as developer;
import 'package:background_sms/background_sms.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:geocoding/geocoding.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:vibration/vibration.dart';

import 'firebase_emulator_config.dart';
import 'local_storage_service.dart';

class SmsAlertService {
  SmsAlertService({
    LocalStorageService? storageService,
    Future<SmsStatus> Function({
      required String phoneNumber,
      required String message,
    })?
    smsSenderOverride,
    void Function(String message)? logSink,
  }) : _storage = storageService ?? const LocalStorageService(),
       _smsSenderOverride = smsSenderOverride,
       _logSink = logSink;

  final LocalStorageService _storage;
  final Future<SmsStatus> Function({
    required String phoneNumber,
    required String message,
  })?
  _smsSenderOverride;
  final void Function(String message)? _logSink;

  void _log(String message) {
    final sink = _logSink;
    if (sink != null) {
      sink(message);
    } else {
      developer.log(message);
    }
  }

  bool get _isTestEnvironment {
    final binding = WidgetsBinding.instance.runtimeType.toString();
    return binding.contains('TestWidgetsFlutterBinding') ||
        binding.contains('AutomatedTestWidgetsFlutterBinding');
  }

  bool get _isEmulatorOrTestEnvironment {
    if (FirebaseEmulatorConfig.isEnabled) return true;
    return _isTestEnvironment;
  }

  Future<void> triggerHapticAlert() async {
    if (_isTestEnvironment) return;
    try {
      final hasVibrator = await Vibration.hasVibrator();
      if (hasVibrator == true) {
        await Vibration.vibrate(pattern: [0, 500, 200, 500]);
      } else {
        await HapticFeedback.heavyImpact();
      }
    } catch (_) {
      try {
        await HapticFeedback.heavyImpact();
      } catch (_) {}
    }
  }

  String _formatSmsDateTime([DateTime? dt]) {
    final now = dt ?? DateTime.now();
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    final monthStr = months[now.month - 1];
    final dayStr = now.day;
    final yearStr = now.year;

    int h = now.hour;
    final ampm = h >= 12 ? 'PM' : 'AM';
    if (h == 0) h = 12;
    if (h > 12) h -= 12;
    final hs = h;
    final mi = now.minute.toString().padLeft(2, '0');
    final sec = now.second.toString().padLeft(2, '0');

    return '$monthStr $dayStr, $yearStr, $hs:$mi:$sec $ampm';
  }

  Future<String> _buildLocationLines({
    double? latitude,
    double? longitude,
    String? locationError,
  }) async {
    if (latitude != null && longitude != null) {
      final latStr = latitude.toStringAsFixed(6);
      final lngStr = longitude.toStringAsFixed(6);
      final rawAddr = await _reverseGeocode(latitude, longitude);

      final coordsBlock = 'Coordinates: $latStr, $lngStr\n'
          'Search these coordinates in Google Maps.';

      if (rawAddr != null && rawAddr.trim().isNotEmpty) {
        var cleanAddr = rawAddr.trim();
        if (cleanAddr.toLowerCase().startsWith('near ')) {
          cleanAddr = cleanAddr.substring(5).trim();
        }
        return 'Loc: $cleanAddr\n$coordsBlock';
      } else {
        return coordsBlock;
      }
    } else {
      return 'Loc: ${locationError ?? "Location unavailable"}';
    }
  }

  bool _isValidStreet(String street) {
    final trimmed = street.trim();
    if (trimmed.isEmpty) return false;

    final lower = trimmed.toLowerCase();
    if (lower == 'unnamed road' || lower == 'unnamed' || lower == 'null') {
      return false;
    }

    // Omit numeric-only street numbers (e.g. "123")
    if (RegExp(r'^\d+$').hasMatch(trimmed)) {
      return false;
    }

    // Omit Plus Codes (e.g. "7Q5F+X9")
    if (RegExp(r'^[A-Za-z0-9]{4,8}\+[A-Za-z0-9]{2,4}$').hasMatch(trimmed)) {
      return false;
    }

    return true;
  }

  Future<String?> _reverseGeocode(double lat, double lng) async {
    if (_isTestEnvironment) {
      return 'Pulong Buhangin, Sta. Maria';
    }
    try {
      final placemarks = await placemarkFromCoordinates(
        lat,
        lng,
      ).timeout(const Duration(seconds: 3));

      if (placemarks.isNotEmpty) {
        final p = placemarks.first;

        final street = (p.thoroughfare ?? p.street ?? '').trim();
        final subLoc = (p.subLocality ?? '').trim();
        final loc = (p.locality ?? p.subAdministrativeArea ?? '').trim();
        final admin = (p.administrativeArea ?? '').trim();

        final parts = <String>[];

        // Priority A: Street + Municipality/City
        if (_isValidStreet(street) && loc.isNotEmpty) {
          parts.add(street);
          parts.add(loc);
        }
        // Priority B: Barangay/SubLocality + Municipality/City
        else if (subLoc.isNotEmpty && loc.isNotEmpty) {
          parts.add(subLoc);
          parts.add(loc);
        }
        // Priority C: Municipality/City + Province
        else if (loc.isNotEmpty && admin.isNotEmpty) {
          parts.add(loc);
          parts.add(admin);
        }
        // Priority D: Barangay/SubLocality + Province
        else if (subLoc.isNotEmpty && admin.isNotEmpty) {
          parts.add(subLoc);
          parts.add(admin);
        }
        // Priority E: Single available component
        else if (loc.isNotEmpty) {
          parts.add(loc);
        } else if (subLoc.isNotEmpty) {
          parts.add(subLoc);
        } else if (admin.isNotEmpty) {
          parts.add(admin);
        }

        // Deduplicate & normalize abbreviations
        final uniqueParts = <String>[];
        final seenLower = <String>{};

        for (var part in parts) {
          var cleaned = part
              .replaceAll('Barangay ', 'Brgy. ')
              .replaceAll('Santa ', 'Sta. ')
              .replaceAll('Saint ', 'St. ')
              .replaceAll('Near ', '')
              .trim();

          cleaned = cleaned.replaceAll(RegExp(r'^\s*,\s*|\s*,\s*$'), '');
          if (cleaned.isEmpty) continue;

          final lower = cleaned.toLowerCase();
          if (!seenLower.contains(lower)) {
            seenLower.add(lower);
            uniqueParts.add(cleaned);
          }
        }

        if (uniqueParts.isNotEmpty) {
          return uniqueParts.join(', ');
        }
      }
    } catch (e) {
      developer.log('SmsAlertService: Reverse geocoding error or timeout: $e');
    }
    return null;
  }

  Future<List<String>> sendManualSos({
    String? studentUid,
    double? latitude,
    double? longitude,
    double? accuracy,
    String? locationError,
    bool isLastKnown = false,
    DateTime? locationCapturedAt,
  }) async {
    final dateTimeStr = _formatSmsDateTime();
    final locLines = await _buildLocationLines(
      latitude: latitude,
      longitude: longitude,
      locationError: locationError,
    );

    final alertMessage = 'LISKO SOS! Student needs help.\n\n'
        '$locLines\n'
        'Date & Time: $dateTimeStr';

    return _internalDispatch(alertMessage, studentUid: studentUid);
  }

  Future<List<String>> dispatchEmergencyAlert({
    required String destination,
    String? studentUid,
    double? latitude,
    double? longitude,
    double? accuracy,
    String? locationError,
    String? customMessage,
    bool isArrived = true,
    bool isLastKnown = false,
    DateTime? locationCapturedAt,
  }) async {
    String alertMessage;

    if (customMessage != null && customMessage.isNotEmpty) {
      alertMessage = customMessage;
    } else {
      final dateTimeStr = _formatSmsDateTime();
      final destText = destination.isNotEmpty ? destination : 'destination';
      final locLines = await _buildLocationLines(
        latitude: latitude,
        longitude: longitude,
        locationError: locationError,
      );

      final header = isArrived
          ? 'LISKO ALERT: Student reached $destText but did not confirm safety.'
          : 'LISKO ALERT: Timer expired!';

      alertMessage = '$header\n\n'
          '$locLines\n'
          'Date & Time: $dateTimeStr';
    }

    return _internalDispatch(alertMessage, studentUid: studentUid);
  }

  Future<List<String>> _internalDispatch(
    String alertMessage, {
    required String? studentUid,
  }) async {
    _log('SmsAlertService: Starting emergency SMS dispatch.');
    await triggerHapticAlert();

    if (_isEmulatorOrTestEnvironment && _smsSenderOverride == null) {
      _log(
        'SmsAlertService: Suppressing native SIM SMS dispatch (SUPPRESSED_EMULATOR).',
      );
      return ['SUPPRESSED_EMULATOR'];
    }

    final normalizedUid = studentUid?.trim();
    if (normalizedUid == null || normalizedUid.isEmpty) {
      _log(
        'SmsAlertService: Missing authenticated studentUid; dispatching to 0 recipients.',
      );
      return [];
    }

    final contacts = await _storage.readContacts(studentUid: normalizedUid);
    if (contacts.isEmpty) {
      _log('SmsAlertService: No trusted contacts configured to receive SOS.');
      return [];
    }

    if (!_isTestEnvironment && _smsSenderOverride == null) {
      _log('SmsAlertService: SMS permission status: checking...');
      final smsStatus = await Permission.sms.status;
      if (!smsStatus.isGranted) {
        final requested = await Permission.sms.request();
        if (!requested.isGranted) {
          _log('SmsAlertService: SMS permission denied.');
          throw Exception('SMS_PERMISSION_DENIED');
        }
      }
    }

    _log('SmsAlertService: Found ${contacts.length} trusted contact(s).');

    final dispatchedTo = <String>[];
    for (var i = 0; i < contacts.length; i++) {
      final contact = contacts[i];
      final recipientLabel = 'recipient #${i + 1}';
      // Improved Phone Number Normalization
      String digitsOnly = contact.phone.replaceAll(RegExp(r'\D'), '');
      String cleanPhone = '';
      if (digitsOnly.startsWith('0')) {
        cleanPhone = '+63${digitsOnly.substring(1)}';
      } else if (digitsOnly.startsWith('63')) {
        cleanPhone = '+$digitsOnly';
      } else if (digitsOnly.length == 10) {
        cleanPhone = '+63$digitsOnly';
      } else {
        cleanPhone = '+$digitsOnly';
      }

      if (cleanPhone.length < 10) {
        _log('SmsAlertService: Invalid phone number format for $recipientLabel. Skipping.');
        continue;
      }

      final sender = _smsSenderOverride;
      if (!_isTestEnvironment || sender != null) {
        try {
          _log('SmsAlertService: Attempting SMS send to $recipientLabel...');

          final result = await (sender != null
                  ? sender(phoneNumber: cleanPhone, message: alertMessage)
                  : BackgroundSms.sendMessage(
                      phoneNumber: cleanPhone,
                      message: alertMessage,
                    ))
              .timeout(const Duration(seconds: 10));

          _log('SmsAlertService: SMS send result for $recipientLabel: $result');

          if (result == SmsStatus.sent) {
            _log('SmsAlertService: SMS handed to Android for $recipientLabel.');
            dispatchedTo.add('${contact.name} ($cleanPhone)');
          } else {
            _log('SmsAlertService: SMS send failed for $recipientLabel. Status: $result. Adding to retry queue.');
            await _addToRetryQueue(cleanPhone, alertMessage, contact.name);
          }
        } on PlatformException catch (e) {
          _log('SmsAlertService: PlatformException (${e.code}) while sending SMS to $recipientLabel. Adding to retry queue.');
          await _addToRetryQueue(cleanPhone, alertMessage, contact.name);
        } catch (e) {
          _log('SmsAlertService: Exception (${e.runtimeType}) while sending SMS to $recipientLabel. Adding to retry queue.');
          await _addToRetryQueue(cleanPhone, alertMessage, contact.name);
        }
      } else {
        dispatchedTo.add('${contact.name} ($cleanPhone)');
      }
    }

    _log('SmsAlertService: Completed SMS dispatch to ${dispatchedTo.length} recipient(s).');
    return dispatchedTo;
  }

  Future<void> _addToRetryQueue(String phone, String message, String name) async {
    try {
      final queue = await _storage.readPendingSmsQueue();
      // Avoid duplicate pending messages for the same phone/content
      final alreadyExists = queue.any((item) => item['phone'] == phone && item['message'] == message);
      if (alreadyExists) return;

      queue.add({
        'phone': phone,
        'message': message,
        'name': name,
        'attempts': 0,
        'lastAttemptAt': DateTime.now().millisecondsSinceEpoch,
      });
      await _storage.savePendingSmsQueue(queue);
      _log('SmsAlertService: Added pending SMS to retry queue (queue size: ${queue.length}).');
    } catch (e) {
      _log('SmsAlertService: Failed to add pending SMS to retry queue (${e.runtimeType}).');
    }
  }

  Future<void> processRetryQueue({bool isTestOverride = false}) async {
    if (_isTestEnvironment && !isTestOverride && _smsSenderOverride == null) {
      return;
    }

    final queue = await _storage.readPendingSmsQueue();
    if (queue.isEmpty) return;

    _log('SmsAlertService: Processing retry queue with ${queue.length} item(s).');
    final List<Map<String, dynamic>> remainingQueue = [];

    for (var i = 0; i < queue.length; i++) {
      final item = queue[i];
      final itemLabel = 'queued item #${i + 1}';
      final phone = item['phone'] as String;
      final message = item['message'] as String;
      final attempts = (item['attempts'] as int) + 1;

      if (attempts > 5) {
        _log('SmsAlertService: Max retries (5) reached for $itemLabel. Dropping message.');
        continue;
      }

      try {
        _log('SmsAlertService: Retry attempt $attempts for $itemLabel...');
        final sender = _smsSenderOverride;
        final result = await (sender != null
                ? sender(phoneNumber: phone, message: message)
                : BackgroundSms.sendMessage(
                    phoneNumber: phone,
                    message: message,
                  ))
            .timeout(const Duration(seconds: 10));

        if (result == SmsStatus.sent) {
          _log('SmsAlertService: Retry successful for $itemLabel.');
        } else {
          _log('SmsAlertService: Retry failed for $itemLabel. Status: $result.');
          item['attempts'] = attempts;
          item['lastAttemptAt'] = DateTime.now().millisecondsSinceEpoch;
          remainingQueue.add(item);
        }
      } catch (e) {
        _log('SmsAlertService: Retry exception (${e.runtimeType}) for $itemLabel.');
        item['attempts'] = attempts;
        item['lastAttemptAt'] = DateTime.now().millisecondsSinceEpoch;
        remainingQueue.add(item);
      }
    }

    await _storage.savePendingSmsQueue(remainingQueue);
  }

  /// Dispatches a safe-arrival confirmation SMS ONLY to the Primary Emergency Contact (contacts[0]).
  /// Does NOT perform GPS acquisition or reverse geocoding.
  Future<List<String>> dispatchPrimaryArrivalSms({
    required String destination,
    String? studentUid,
  }) async {
    final dateTimeStr = _formatSmsDateTime();
    final destText = destination.isNotEmpty ? destination : 'destination';

    final alertMessage =
        'LisKo: Student arrived safely at $destText.\n\n'
        'Date & Time: $dateTimeStr';

    return _internalDispatchPrimaryOnly(alertMessage, studentUid: studentUid);
  }

  /// Sends SMS ONLY to the Primary Emergency Contact (contacts[0] / contacts.first).
  Future<List<String>> _internalDispatchPrimaryOnly(
    String alertMessage, {
    required String? studentUid,
  }) async {
    _log('SmsAlertService: Starting Primary-only safe-arrival SMS dispatch.');

    if (_isEmulatorOrTestEnvironment && _smsSenderOverride == null) {
      _log(
        'SmsAlertService: Suppressing Primary safe-arrival native SIM SMS dispatch (SUPPRESSED_EMULATOR).',
      );
      return ['SUPPRESSED_EMULATOR'];
    }

    final normalizedUid = studentUid?.trim();
    if (normalizedUid == null || normalizedUid.isEmpty) {
      _log(
        'SmsAlertService: Missing authenticated studentUid; dispatching safe-arrival SMS to 0 recipients.',
      );
      return [];
    }

    final contacts = await _storage.readContacts(studentUid: normalizedUid);
    if (contacts.isEmpty) {
      _log('SmsAlertService: No trusted contacts configured to receive safe-arrival SMS.');
      return [];
    }

    final primaryContact = contacts.first;

    if (!_isTestEnvironment && _smsSenderOverride == null) {
      final smsStatus = await Permission.sms.status;
      if (!smsStatus.isGranted) {
        final requested = await Permission.sms.request();
        if (!requested.isGranted) {
          _log('SmsAlertService: SMS permission denied for safe-arrival SMS.');
          return [];
        }
      }
    }

    // Phone Number Normalization
    String digitsOnly = primaryContact.phone.replaceAll(RegExp(r'\D'), '');
    String cleanPhone = '';
    if (digitsOnly.startsWith('0')) {
      cleanPhone = '+63${digitsOnly.substring(1)}';
    } else if (digitsOnly.startsWith('63')) {
      cleanPhone = '+$digitsOnly';
    } else if (digitsOnly.length == 10) {
      cleanPhone = '+63$digitsOnly';
    } else {
      cleanPhone = '+$digitsOnly';
    }

    if (cleanPhone.length < 10) {
      _log('SmsAlertService: Invalid phone number format for primary contact.');
      return [];
    }

    final dispatchedTo = <String>[];
    final sender = _smsSenderOverride;
    if (!_isTestEnvironment || sender != null) {
      try {
        final result = await (sender != null
            ? sender(phoneNumber: cleanPhone, message: alertMessage)
            : BackgroundSms.sendMessage(
                phoneNumber: cleanPhone,
                message: alertMessage,
              ));

        if (result == SmsStatus.sent) {
          _log('SmsAlertService: Safe-arrival SMS sent to primary contact (1 recipient).');
          dispatchedTo.add('${primaryContact.name} ($cleanPhone)');
        }
      } catch (e) {
        _log('SmsAlertService: Exception (${e.runtimeType}) while sending safe-arrival SMS to primary contact.');
      }
    } else {
      dispatchedTo.add('${primaryContact.name} ($cleanPhone)');
    }

    return dispatchedTo;
  }
}
