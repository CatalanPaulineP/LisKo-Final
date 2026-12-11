// ==============================================================================
// Lisko Mobile Safety Application - COR Schedule Verification
// File: lib/screens/cor_schedule_screen.dart
//
// Role & Architectural Context:
// Interface for uploading PUP COR PDF / Image files and verifying the extracted schedule.
// Aligns with the core LisKo design system (Crimson/Slate/Canvas).
// ==============================================================================

import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:google_fonts/google_fonts.dart';

import '../constants/app_colors.dart';
import '../constants/app_icons.dart';
import '../services/cor_parser_service.dart';
import '../services/local_storage_service.dart';
import '../services/notification_service.dart';
import '../services/background_service_setup.dart';
import '../widgets/action_buttons.dart';
import '../widgets/app_icon.dart';
import '../widgets/inverted_header_scaffold.dart';

class CorScheduleScreen extends StatefulWidget {
  const CorScheduleScreen({super.key});

  @override
  State<CorScheduleScreen> createState() => _CorScheduleScreenState();
}

class _CorScheduleScreenState extends State<CorScheduleScreen> {
  final CorParserService _parser = CorParserService();
  final LocalStorageService _storage = const LocalStorageService();

  List<DailySchedule> _currentSchedule = CorParserService.getDefaultSchedule();
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _loadExisting();
  }

  Future<void> _loadExisting() async {
    final existing = await _storage.readCorSchedule();
    if (existing != null && mounted) {
      setState(() => _currentSchedule = existing);
    }
  }

  Future<void> _pickAndParse() async {
    setState(() => _isLoading = true);
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['pdf', 'jpg', 'jpeg', 'png'],
        withData: true,
      );

      if (result != null) {
        final fileObj = result.files.single;
        final extension = (fileObj.extension ?? '').toLowerCase();
        final isImage = ['jpg', 'jpeg', 'png'].contains(extension);

        final List<DailySchedule> parsed;
        if (fileObj.bytes != null) {
          final bytes = fileObj.bytes!;
          parsed = isImage
              ? await _parser.parseImageFromBytes(bytes)
              : await _parser.parseCorPdfFromBytes(bytes);
        } else if (fileObj.path != null) {
          final file = File(fileObj.path!);
          final bytes = await file.readAsBytes();
          parsed = isImage
              ? await _parser.parseImageFromBytes(bytes)
              : await _parser.parseCorPdfFromBytes(bytes);
        } else {
          throw Exception('The selected file could not be read.');
        }

        debugPrint('CorScheduleScreen: Parsed ${parsed.where((d) => !d.isOffDay).length} active days from $extension');
        _handleParsingResult(parsed);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to parse file: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _handleParsingResult(List<DailySchedule> parsed) {
    final activeDays = parsed.where((d) => !d.isOffDay).length;

    setState(() => _currentSchedule = parsed);

    if (mounted) {
      if (activeDays == 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No schedule detected. You can still set your times manually below.'),
            backgroundColor: Colors.orange,
            duration: Duration(seconds: 6),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('COR parsed successfully! Found $activeDays active days.')),
        );
      }
    }
  }

  Future<void> _promptTimeSelectionForDay(int index, DailySchedule day) async {
    // 1. Prompt Start Time
    final pickedStart = await showTimePicker(
      context: context,
      initialTime: const TimeOfDay(hour: 8, minute: 0),
      helpText: 'SELECT START TIME FOR ${day.day.toUpperCase()}',
    );

    if (pickedStart == null || !mounted) {
      // User cancelled -> keep day OFF
      setState(() {
        _currentSchedule[index] = day.copyWith(isOffDay: true);
      });
      return;
    }

    // 2. Prompt End Time
    final pickedEnd = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: (pickedStart.hour + 1) % 24,
        minute: pickedStart.minute,
      ),
      helpText: 'SELECT END TIME FOR ${day.day.toUpperCase()}',
    );

    if (pickedEnd == null || !mounted) {
      // User cancelled -> keep day OFF
      setState(() {
        _currentSchedule[index] = day.copyWith(isOffDay: true);
      });
      return;
    }

    final startMins = pickedStart.hour * 60 + pickedStart.minute;
    final endMins = pickedEnd.hour * 60 + pickedEnd.minute;

    if (endMins <= startMins) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('End time must be after start time. Day remains off.'),
            backgroundColor: Colors.orange,
          ),
        );
        setState(() {
          _currentSchedule[index] = day.copyWith(isOffDay: true);
        });
      }
      return;
    }

    final formattedStart =
        '${pickedStart.hour.toString().padLeft(2, '0')}:${pickedStart.minute.toString().padLeft(2, '0')}';
    final formattedEnd =
        '${pickedEnd.hour.toString().padLeft(2, '0')}:${pickedEnd.minute.toString().padLeft(2, '0')}';

    setState(() {
      _currentSchedule[index] = day.copyWith(
        isOffDay: false,
        startTime: formattedStart,
        endTime: formattedEnd,
      );
    });
  }

  Future<void> _editTime(int index, bool isStart) async {
    final day = _currentSchedule[index];
    final currentStr = isStart ? day.startTime : day.endTime;

    TimeOfDay initial = const TimeOfDay(hour: 8, minute: 0);
    if (currentStr != null) {
      try {
        final parts = currentStr.split(':');
        initial = TimeOfDay(hour: int.parse(parts[0]), minute: int.parse(parts[1]));
      } catch (_) {}
    }

    final picked = await showTimePicker(
      context: context,
      initialTime: initial,
      helpText: isStart ? 'SELECT START TIME' : 'SELECT END TIME',
    );

    if (picked != null && mounted) {
      final formatted = '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
      setState(() {
        if (isStart) {
          _currentSchedule[index] = day.copyWith(startTime: formatted, isOffDay: false);
        } else {
          _currentSchedule[index] = day.copyWith(endTime: formatted, isOffDay: false);
        }
      });
    }
  }

  Future<void> _save() async {
    final activeCount = _currentSchedule.where((d) => !d.isOffDay).length;
    debugPrint('CorScheduleScreen: Saving schedule with $activeCount active days');

    // 1. Save to local storage first
    await _storage.saveCorSchedule(_currentSchedule);

    // 2. Clear today's trigger locks so the updated schedule can fire immediately if needed
    await _storage.clearSuggestionLocks();

    // 3. Refresh commute notifications
    try {
      await NotificationService.instance.scheduleCommuteNotifications(_currentSchedule);

      // Trigger an immediate proactive check so if 'now' is in a window, it fires immediately.
      await triggerProactiveCheck();
      FlutterBackgroundService().invoke('checkProactiveNow');
    } catch (e) {
      debugPrint('CorScheduleScreen: Notification scheduling error: $e');
    }

    if (mounted) {
      // 4. Show feedback via ScaffoldMessenger
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Schedule saved. Safety windows updated.',
            style: GoogleFonts.plusJakartaSans(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
          backgroundColor: AppColors.primary,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      );

      // 5. Immediately close the screen
      final nav = Navigator.of(context);
      final didPop = await nav.maybePop();
      if (!didPop && mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return InvertedHeaderScaffold(
      headerHeight: 64,
      header: StudentPageHeader(
        title: 'Class Schedule',
        subtitle: 'Manage extracted schedule and safety windows',
        onBack: () => Navigator.pop(context),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildUploadCard(),
            const SizedBox(height: 24),
            Text(
              'WEEKLY WINDOWS',
              style: GoogleFonts.plusJakartaSans(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: AppColors.body,
                letterSpacing: 1.2,
              ),
            ),
            const SizedBox(height: 12),
            ..._currentSchedule.map((day) => _buildDayCard(day)),
            const SizedBox(height: 32),
            PrimaryButton(
              label: 'CONFIRM SCHEDULE',
              onPressed: _save,
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Widget _buildUploadCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: AppColors.primaryContainer,
              shape: BoxShape.circle,
            ),
            child: const Center(
              child: AppIcon.standard(
                AppIcons.editLocation,
                color: AppColors.primary,
                size: 28,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Upload PUP COR',
            style: GoogleFonts.plusJakartaSans(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: AppColors.header,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Upload your COR PDF or image to automatically add your class schedule, or enter your schedule manually.',
            textAlign: TextAlign.center,
            style: GoogleFonts.plusJakartaSans(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: AppColors.body,
            ),
          ),
          const SizedBox(height: 20),
          _isLoading
              ? const CircularProgressIndicator(color: AppColors.primary)
              : OutlinedButton(
                  onPressed: _pickAndParse,
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: AppColors.primary),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                  ),
                  child: Text(
                    'SELECT FILE (PDF / IMAGE)',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: AppColors.primary,
                    ),
                  ),
                ),
        ],
      ),
    );
  }

  Widget _buildDayCard(DailySchedule day) {
    final index = _currentSchedule.indexWhere((s) => s.day == day.day);

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: day.isOffDay ? AppColors.border : AppColors.primary.withValues(alpha: 0.2),
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 48,
            child: Text(
              day.day.toUpperCase(),
              style: GoogleFonts.plusJakartaSans(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: day.isOffDay ? AppColors.body : AppColors.header,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: day.isOffDay
                ? InkWell(
                    onTap: () async {
                      if (day.startTime == null || day.endTime == null) {
                        await _promptTimeSelectionForDay(index, day);
                      } else {
                        setState(() {
                          _currentSchedule[index] = day.copyWith(isOffDay: false);
                        });
                      }
                    },
                    child: Text(
                      'Off',
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.body.withValues(alpha: 0.5),
                      ),
                    ),
                  )
                : Row(
                    children: [
                      GestureDetector(
                        onTap: () => _editTime(index, true),
                        child: Text(
                          _to12h(day.startTime),
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: AppColors.primary,
                            decoration: TextDecoration.underline,
                            decorationColor: AppColors.primary.withValues(alpha: 0.3),
                          ),
                        ),
                      ),
                      Text(
                        ' - ',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: AppColors.header,
                        ),
                      ),
                      GestureDetector(
                        onTap: () => _editTime(index, false),
                        child: Text(
                          _to12h(day.endTime),
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: AppColors.primary,
                            decoration: TextDecoration.underline,
                            decorationColor: AppColors.primary.withValues(alpha: 0.3),
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
          Switch(
            value: !day.isOffDay,
            activeThumbColor: AppColors.primary,
            onChanged: (val) async {
              if (val) {
                if (day.startTime == null || day.endTime == null) {
                  await _promptTimeSelectionForDay(index, day);
                } else {
                  setState(() {
                    _currentSchedule[index] = day.copyWith(isOffDay: false);
                  });
                }
              } else {
                setState(() {
                  _currentSchedule[index] = day.copyWith(isOffDay: true);
                });
              }
            },
          ),
        ],
      ),
    );
  }

  String _to12h(String? time24) {
    if (time24 == null) return '--:--';
    try {
      final parts = time24.split(':');
      int h = int.parse(parts[0]);
      final m = parts[1];
      final suffix = h >= 12 ? 'PM' : 'AM';
      if (h > 12) h -= 12;
      if (h == 0) h = 12;
      return '$h:$m $suffix';
    } catch (_) {
      return time24;
    }
  }
}
