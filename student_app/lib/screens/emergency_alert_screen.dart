import 'dart:async';
import 'package:flutter/material.dart';
import 'package:vibration/vibration.dart';
import '../constants/app_colors.dart';

class EmergencyAlertScreen extends StatefulWidget {
  const EmergencyAlertScreen({
    super.key,
    required this.onExecute,
    required this.onCancel,
    this.isManualSos = true,
    this.onExtend,
    this.immediateExecute = false,
    this.skipCompletionDelay = false,
    this.parentLinkNotice,
  });

  final Future<void> Function() onExecute;
  final VoidCallback onCancel;
  final bool isManualSos;
  final VoidCallback? onExtend;
  final bool immediateExecute;
  final bool skipCompletionDelay;

  /// Optional non-blocking notice shown when no active Parent is connected or
  /// link verification is unavailable (e.g. offline), clarifying that trusted
  /// contacts are the available SMS notification route.
  final String? parentLinkNotice;

  @override
  State<EmergencyAlertScreen> createState() => _EmergencyAlertScreenState();
}

class _EmergencyAlertScreenState extends State<EmergencyAlertScreen> {
  late int countdown;
  Timer? _timer;
  bool _executing = false;
  bool _done = false;

  @override
  void initState() {
    countdown = widget.immediateExecute ? 0 : (widget.isManualSos ? 5 : 90);
    super.initState();
    if (widget.immediateExecute) {
      Future.microtask(() {
        if (mounted) _executeAlert();
      });
    } else {
      _startCountdown();
    }
  }

  void _startCountdown() {
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) return;
      if (countdown > 0) {
        setState(() => countdown--);
        if (countdown == 0) {
          _timer?.cancel();
          Vibration.cancel();
          _executeAlert();
        }
      }
    });
  }

  Future<void> _executeAlert() async {
    if (_executing || _done) return;
    setState(() {
      countdown = 0;
      _executing = true;
    });
    
    await widget.onExecute();
    
    if (mounted) {
      setState(() {
        _executing = false;
        _done = true;
      });
      if (!widget.skipCompletionDelay) {
        Future.delayed(const Duration(seconds: 2), () {
          if (mounted && Navigator.of(context).canPop()) {
            Navigator.of(context).pop(true);
          }
        });
      }
    }
  }

  void _cancel() {
    _timer?.cancel();
    Vibration.cancel();
    widget.onCancel();
    Navigator.pop(context, false);
  }

  @override
  void dispose() {
    _timer?.cancel();
    Vibration.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.primary,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 20.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              const Spacer(),
              Container(
                width: 100,
                height: 100,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(50),
                ),
                child: Icon(
                  _done ? Icons.check_rounded : Icons.warning_rounded,
                  size: 50,
                  color: AppColors.primary,
                ),
              ),
                const SizedBox(height: 20),
                Text(
                  widget.isManualSos ? 'Manual SOS Triggered' : 'Inactivity Safety Alert',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 32,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                _done 
                  ? 'SMS Sent & Location Shared'
                  : 'Sending Alert\nLocation Shared\nSMS Sent',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: Colors.white70,
                  height: 1.4,
                ),
              ),
              const Spacer(),
              if (!_done && !_executing) ...[
                const Text(
                  'ALERTING CONTACTS IN',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    letterSpacing: 1.2,
                    fontWeight: FontWeight.w800,
                    color: Colors.white70,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  '$countdown',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 72,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
                const Spacer(),
              ],
              if (widget.parentLinkNotice != null &&
                  widget.parentLinkNotice!.trim().isNotEmpty) ...[
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 16),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Text(
                    widget.parentLinkNotice!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
              if (_executing)
                const CircularProgressIndicator(color: Colors.white),
              const Spacer(),
              if (!_done && !_executing)
                if (widget.isManualSos)
                  SizedBox(
                    width: double.infinity,
                    height: 56,
                    child: ElevatedButton(
                      onPressed: _cancel,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: AppColors.primary,
                        elevation: 0,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      child: const Text('Cancel', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                    ),
                  )
                else
                  Column(
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: ElevatedButton(
                              onPressed: _cancel, // I'm Safe
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppColors.success,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 4),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                              ),
                              child: const FittedBox(child: Text("I'm Safe", style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold))),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: ElevatedButton(
                              onPressed: () {
                                widget.onExtend?.call();
                                Navigator.pop(context);
                              },
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.white24,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 4),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                              ),
                              child: const FittedBox(child: Text("+15 mins", style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold))),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton(
                          onPressed: () {
                            _timer?.cancel();
                            Vibration.cancel();
                            _executeAlert();
                          },
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.white,
                            foregroundColor: AppColors.primary,
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                          child: const Text("Need Help / SOS", style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                        ),
                      ),
                    ],
                  ),
            ],
          ),
        ),
      ),
    );
  }
}

