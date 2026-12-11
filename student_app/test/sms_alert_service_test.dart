import 'package:flutter_app/services/sms_alert_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SmsAlertService Emulator Silent Safeguards', () {
    test('1. Test environment suppresses native SIM SMS and returns SUPPRESSED_EMULATOR outcome', () async {
      final smsService = SmsAlertService();
      final result = await smsService.sendManualSos(
        latitude: 14.8,
        longitude: 121.0,
      );

      expect(result, equals(['SUPPRESSED_EMULATOR']));
      expect(result.contains('SUPPRESSED_EMULATOR'), isTrue);
    });

    test('2. dispatchEmergencyAlert in emulator mode returns SUPPRESSED_EMULATOR outcome without error', () async {
      final smsService = SmsAlertService();
      final result = await smsService.dispatchEmergencyAlert(
        destination: 'Campus',
        latitude: 14.8,
        longitude: 121.0,
      );

      expect(result, equals(['SUPPRESSED_EMULATOR']));
    });

    test('3. dispatchPrimaryArrivalSms in emulator mode returns SUPPRESSED_EMULATOR outcome without error', () async {
      final smsService = SmsAlertService();
      final result = await smsService.dispatchPrimaryArrivalSms(
        destination: 'Campus',
      );

      expect(result, equals(['SUPPRESSED_EMULATOR']));
    });
  });
}
