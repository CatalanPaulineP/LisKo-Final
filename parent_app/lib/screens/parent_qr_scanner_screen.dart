import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../models/student_qr_payload.dart';
import '../theme/app_theme.dart';
import '../widgets/inverted_header_scaffold.dart';
import '../widgets/ui_helpers.dart';

/// Scanner screen for scanning a Student QR code using `mobile_scanner`.
///
/// Features:
/// - Single-scan duplicate prevention.
/// - Validates JSON payload format (`{"type":"lisko_student","version":1,"studentUid":"..."}`).
/// - Confirmation bottom sheet displaying scanned Student UID.
/// - Explicit notice that scanning does NOT automatically link accounts.
/// - Torch and camera flip controls.
/// - Camera permission denial and error handling.
class ParentQrScannerScreen extends StatefulWidget {
  const ParentQrScannerScreen({
    this.controller,
    this.onScanComplete,
    super.key,
  });

  /// Optional controller override for dependency injection in tests.
  final MobileScannerController? controller;

  /// Optional callback for handling scan result directly in widget tests.
  final ValueChanged<StudentQrPayload>? onScanComplete;

  @override
  State<ParentQrScannerScreen> createState() => _ParentQrScannerScreenState();
}

class _ParentQrScannerScreenState extends State<ParentQrScannerScreen> {
  late final MobileScannerController _controller = widget.controller ??
      MobileScannerController(
        detectionSpeed: DetectionSpeed.noDuplicates,
        torchEnabled: false,
      );

  bool _hasScanned = false;
  String? _errorMessage;

  @override
  void dispose() {
    // Only dispose if we created the controller internally
    if (widget.controller == null) {
      _controller.dispose();
    }
    super.dispose();
  }

  @visibleForTesting
  void handleDetect(BarcodeCapture capture) {
    if (_hasScanned) return;

    final barcodes = capture.barcodes;
    for (final barcode in barcodes) {
      final rawValue = barcode.rawValue;
      if (rawValue != null && rawValue.trim().isNotEmpty) {
        processRawCode(rawValue);
        break;
      }
    }
  }

  @visibleForTesting
  void processRawCode(String rawCode) {
    if (_hasScanned) return;
    setState(() {
      _hasScanned = true;
      _errorMessage = null;
    });

    try {
      final payload = StudentQrPayload.parseRawJson(rawCode);
      widget.onScanComplete?.call(payload);
      _controller.stop();
      _showConfirmationSheet(payload);
    } on FormatException catch (e) {
      setState(() {
        _errorMessage = e.message;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.message),
          backgroundColor: AppColors.primary,
          behavior: SnackBarBehavior.floating,
          action: SnackBarAction(
            label: 'Try Again',
            textColor: Colors.white,
            onPressed: _resumeScanning,
          ),
        ),
      );
    } catch (_) {
      const msg = 'Invalid or unreadable QR code. Please try again.';
      setState(() {
        _errorMessage = msg;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(msg),
          backgroundColor: AppColors.primary,
          behavior: SnackBarBehavior.floating,
          action: SnackBarAction(
            label: 'Try Again',
            textColor: Colors.white,
            onPressed: _resumeScanning,
          ),
        ),
      );
    }
  }

  void _resumeScanning() {
    setState(() {
      _hasScanned = false;
      _errorMessage = null;
    });
    _controller.start();
  }

  void _showConfirmationSheet(StudentQrPayload payload) {
    showModalBottomSheet<void>(
      context: context,
      isDismissible: false,
      enableDrag: false,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 64,
                  height: 64,
                  decoration: const BoxDecoration(
                    color: AppColors.successBackground,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.qr_code_scanner_rounded,
                    size: 36,
                    color: AppColors.successText,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'Student QR Scanned',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Valid LisKo Student QR code detected.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                SurfaceCard(
                  child: Row(
                    children: [
                      const CircleAvatar(
                        backgroundColor: AppColors.successBackground,
                        child: Icon(
                          Icons.person_rounded,
                          color: AppColors.successText,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Student Account ID',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 2),
                            SelectableText(
                              payload.studentUid,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                                fontFamily: 'monospace',
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.warningBackground,
                    borderRadius: BorderRadius.circular(AppRadii.card),
                    border: Border.all(
                      color: AppColors.warning.withValues(alpha: 0.3),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.info_outline_rounded,
                        color: AppColors.warning,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Note: Scanning verifies the Student ID. Accounts are not linked until the Student approves.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: AppColors.warning,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                AppActionButton(
                  label: 'Use This Student ID',
                  tone: ActionButtonTone.info,
                  onPressed: () {
                    Navigator.of(sheetContext).pop();
                    Navigator.of(context).pop(payload.studentUid);
                  },
                ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () {
                    Navigator.of(sheetContext).pop();
                    _resumeScanning();
                  },
                  child: const Text('Scan Again'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return InvertedHeaderScaffold(
      headerHeight: 88,
      header: PageHeader(
        title: 'Scan Student QR Code',
        onBack: () => Navigator.of(context).maybePop(),
      ),
      body: Stack(
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: handleDetect,
            errorBuilder: (context, error, child) {
              return _buildCameraErrorView(context, error);
            },
          ),
          _buildViewfinderOverlay(context),
          Positioned(
            top: 16,
            right: 16,
            child: Row(
              children: [
                _buildCircularIconButton(
                  icon: Icons.flash_on_rounded,
                  onPressed: () => _controller.toggleTorch(),
                  tooltip: 'Toggle Flash',
                ),
                const SizedBox(width: 12),
                _buildCircularIconButton(
                  icon: Icons.flip_camera_android_rounded,
                  onPressed: () => _controller.switchCamera(),
                  tooltip: 'Switch Camera',
                ),
              ],
            ),
          ),
          Positioned(
            bottom: 32,
            left: 20,
            right: 20,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: AppColors.header.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(AppRadii.pill),
              ),
              child: Text(
                _errorMessage ??
                    'Align your student’s LisKo QR code within the frame.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCircularIconButton({
    required IconData icon,
    required VoidCallback onPressed,
    required String tooltip,
  }) {
    return Material(
      color: AppColors.header.withValues(alpha: 0.75),
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: IconButton(
        icon: Icon(icon, color: Colors.white),
        tooltip: tooltip,
        onPressed: onPressed,
      ),
    );
  }

  Widget _buildViewfinderOverlay(BuildContext context) {
    return Center(
      child: Container(
        width: 250,
        height: 250,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: _hasScanned ? AppColors.successText : AppColors.info,
            width: 3,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.3),
              blurRadius: 10,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCameraErrorView(BuildContext context, MobileScannerException error) {
    final theme = Theme.of(context);
    final isPermissionError =
        error.errorCode == MobileScannerErrorCode.permissionDenied;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: SurfaceCard(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isPermissionError
                    ? Icons.camera_alt_outlined
                    : Icons.error_outline_rounded,
                size: 48,
                color: theme.colorScheme.error,
              ),
              const SizedBox(height: 16),
              Text(
                isPermissionError
                    ? 'Camera Permission Required'
                    : 'Camera Unavailable',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                isPermissionError
                    ? 'Camera permission is required to scan your student’s QR code. Please enable camera access in your device settings.'
                    : 'Unable to initialize device camera. Please check your camera or try entering the code manually.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 20),
              AppActionButton(
                label: 'Close Scanner',
                tone: ActionButtonTone.info,
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
