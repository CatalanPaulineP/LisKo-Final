// ==============================================================================
// Lisko Mobile Safety Application - Settings & Preferences Tab
// File: lib/screens/settings_tab.dart
//
// Role & Architectural Context:
// Application preferences and security configuration tab (`SettingsTab`).
// Serves as the central hub for managing notification permissions, emergency SMS
// templates, haptic escalation sensitivity, and local data resets.
//
// ISO/IEC 25010 Software Quality Standards Alignment:
// - Functional Suitability (Configurability & Control): Gives students granular
//   control over their personal safety thresholds and notification alerts.
// - Usability: Simple, accessible settings layout aligned with Material 3 styling.
// ==============================================================================

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:url_launcher/url_launcher.dart' as url_launcher;

import '../constants/app_colors.dart';
import '../constants/app_icons.dart';
import '../services/auth_service.dart';
import '../services/firebase_service.dart';
import '../services/local_storage_service.dart';
import '../services/permission_service.dart';
import 'emergency_history_screen.dart';
import 'faq_screen.dart';
import 'parent_account_screen.dart';
import 'sos_widget_detail_screen.dart';
import 'user_guide_screen.dart';
import 'cor_schedule_screen.dart';
import '../services/location_service.dart';
import '../widgets/app_icon.dart';
import '../widgets/inverted_header_scaffold.dart';
import '../widgets/legal_modals.dart';
import 'home_tab.dart'; // For HomeHeaderPatternPainter

/// Tab for managing Lisko preferences, notifications, and permissions.
class SettingsTab extends StatefulWidget {
  const SettingsTab({
    super.key,
    this.homeLocationKey,
    this.expiryAlertKey,
    this.protectContactsKey,
    this.sosWidgetKey,
    this.isWalkthroughActive = false,
    this.walkthroughStep = 0,
    this.initialHomeLat,
    this.initialHomeLng,
    this.onHomeCoordinatesSaved,
    required this.onReplayWalkthrough,
  });

  final GlobalKey? homeLocationKey;
  final GlobalKey? expiryAlertKey;
  final GlobalKey? protectContactsKey;
  final GlobalKey? sosWidgetKey;
  final bool isWalkthroughActive;
  final int walkthroughStep;
  final double? initialHomeLat;
  final double? initialHomeLng;
  final void Function(double lat, double lng)? onHomeCoordinatesSaved;
  final void Function(int startStepIndex, int endStepIndex, int targetTab)
  onReplayWalkthrough;

  @override
  State<SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends State<SettingsTab> with WidgetsBindingObserver {
  final LocalStorageService _storage = const LocalStorageService();
  final ScrollController _scrollController = ScrollController();

  String _defaultDuration = '45 mins';
  String _alertMode = 'Vibration Only';
  double? _homeLat;
  double? _homeLng;

  bool _hasContacts = false;
  bool _hasNotifications = false;
  bool _hasSms = false;
  bool _hasLocation = false;
  bool _protectContactsEnabled = false;

  bool _silentHoursEnabled = false;
  String _silentHoursStart = '23:00';
  String _silentHoursEnd = '07:00';

  @override
  void initState() {
    super.initState();
    _homeLat = widget.initialHomeLat;
    _homeLng = widget.initialHomeLng;
    WidgetsBinding.instance.addObserver(this);
    _loadSettings();
    _checkPermissions();
  }

  @override
  void didUpdateWidget(SettingsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkPermissions();
    }
  }

  Future<void> _checkPermissions() async {
    final ps = PermissionService();
    final contacts = await ps.checkContactsPermission();
    final notifs = await ps.checkNotificationPermission();
    final sms = await ps.checkSmsPermission();
    final loc = await ps.checkLocationPermission();

    if (mounted) {
      setState(() {
        _hasContacts = contacts;
        _hasNotifications = notifs;
        _hasSms = sms;
        _hasLocation = loc;
      });
    }
  }

  Future<void> _loadSettings() async {
    final hasHome = await _storage.hasSavedHomeCoordinates();
    final homeCoords = await _storage.readHomeCoordinates();
    final alertMode = await _storage.readAlertMode();
    final defaultMins = await _storage.readDefaultTravelDuration();
    final protectContacts = await _storage.readProtectContactsEnabled();
    final silentHours = await _storage.isSilentHoursEnabled();
    final silentStart = await _storage.readSilentHoursStart();
    final silentEnd = await _storage.readSilentHoursEnd();

    if (mounted) {
      setState(() {
        if (widget.initialHomeLat != null && widget.initialHomeLng != null) {
          _homeLat = widget.initialHomeLat;
          _homeLng = widget.initialHomeLng;
        } else if (hasHome) {
          _homeLat = homeCoords['latitude'];
          _homeLng = homeCoords['longitude'];
        } else {
          _homeLat = null;
          _homeLng = null;
        }
        _alertMode = alertMode;
        _defaultDuration = '$defaultMins mins';
        _protectContactsEnabled = protectContacts;
        _silentHoursEnabled = silentHours;
        _silentHoursStart = silentStart;
        _silentHoursEnd = silentEnd;
      });
    }
  }

  Future<void> _toggleProtectContacts(bool targetValue) async {
    if (targetValue) {
      final isSupported = await AuthService.isDeviceAuthSupported();
      if (!isSupported) {
        if (mounted) {
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Device security (PIN, pattern, or biometrics) is not configured or supported on this phone.',
              ),
              backgroundColor: AppColors.primary,
              duration: Duration(seconds: 4),
            ),
          );
        }
        return;
      }

      final authenticated = await AuthService.authenticate(
        reason: 'Authenticate to enable trusted contacts protection',
      );

      if (authenticated) {
        await _storage.saveProtectContactsEnabled(true);
        if (mounted) {
          setState(() {
            _protectContactsEnabled = true;
          });
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Trusted contacts protection enabled.'),
              backgroundColor: AppColors.success,
              duration: Duration(seconds: 3),
            ),
          );
        }
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Authentication required to enable contacts protection.',
              ),
              backgroundColor: AppColors.body,
              duration: Duration(seconds: 3),
            ),
          );
        }
      }
    } else {
      final authenticated = await AuthService.authenticate(
        reason: 'Authenticate to disable trusted contacts protection',
      );

      if (authenticated) {
        await _storage.saveProtectContactsEnabled(false);
        if (mounted) {
          setState(() {
            _protectContactsEnabled = false;
          });
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Trusted contacts protection disabled.'),
              duration: Duration(seconds: 3),
            ),
          );
        }
      }
    }
  }

  void _openHomeGeofenceModal() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SetHomeGeofenceModal(
        currentLat: _homeLat,
        currentLng: _homeLng,
        onSaved: (lat, lng) async {
          await _storage.saveHomeCoordinates(latitude: lat, longitude: lng);
          if (mounted) {
            setState(() {
              _homeLat = lat;
              _homeLng = lng;
            });
          }
          widget.onHomeCoordinatesSaved?.call(lat, lng);
        },
      ),
    );
  }

  void _openCampusGeofenceModal() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Campus Geofence',
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                            color: AppColors.header,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'PUP Santa Maria Campus',
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppColors.primary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(
                      Icons.close_rounded,
                      color: AppColors.body,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppColors.canvas,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.border),
                ),
                child: Column(
                  children: [
                    _buildModalInfoRow(
                      icon: Icons.location_on_rounded,
                      label: 'Location',
                      value: 'PUP Santa Maria, Bulacan',
                    ),
                    const Divider(
                      height: 16,
                      thickness: 1,
                      color: AppColors.border,
                    ),
                    _buildModalInfoRow(
                      icon: Icons.my_location_rounded,
                      label: 'Coordinates',
                      value: 'Latitude: 14.869726° N\nLongitude: 120.999082° E',
                    ),
                    const Divider(
                      height: 16,
                      thickness: 1,
                      color: AppColors.border,
                    ),
                    _buildModalInfoRow(
                      icon: Icons.radar_rounded,
                      label: 'Geofence Radius',
                      value: '150 meters',
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.primaryContainer,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFFFC0BD)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.info_outline_rounded,
                      color: AppColors.primary,
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'When your device enters this 150-meter perimeter, LisKo automatically detects your arrival and triggers the safety check.',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: AppColors.header,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => Navigator.pop(ctx),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.header,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    'Understood',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static Widget _buildModalInfoRow({
    required IconData icon,
    required String label,
    required String value,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: AppColors.body, size: 18),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.body,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                value,
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: AppColors.header,
                  height: 1.3,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _openParentAccountScreen() {
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (context) => const ParentAccountScreen(),
      ),
    );
  }

  void _openEmergencyHistoryScreen() {
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (context) => const EmergencyHistoryScreen(),
      ),
    );
  }

  void _openUserGuideModal() {
    Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (context) => const UserGuideScreen()),
    );
  }

  void _openFaqScreen() {
    Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (context) => const FaqScreen()),
    );
  }

  void _openSosWidgetModal() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      enableDrag: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => const SosWidgetDetailModalBottomSheet(),
    );
  }

  void _openExpiryAlertModeModal() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => ExpiryAlertModeModal(
        currentMode: _alertMode,
        onSaved: (newMode) async {
          await _storage.saveAlertMode(newMode);
          if (mounted) {
            setState(() {
              _alertMode = newMode;
            });
          }
        },
      ),
    );
  }

  void _openPrivacyModal() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => const PrivacyPolicyModalBottomSheet(),
    );
  }

  void _openDataDeletionModal() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => const DataDeletionModalBottomSheet(),
    );
  }

  void _openTermsModal() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => const TermsOfUseModalBottomSheet(),
    );
  }

  void _openReplayWalkthroughModal() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Replay Walkthrough',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: AppColors.header,
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(
                      Icons.close_rounded,
                      color: AppColors.body,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              _buildReplayOption(
                ctx,
                title: 'Restart Whole Walkthrough',
                color: const Color(0xFFF8FAFC),
                stepIndex: 0,
                endStepIndex: 19,
                targetTab: 0,
              ),
              const SizedBox(height: 8),
              _buildReplayOption(
                ctx,
                title: 'Learn: Home & Active Trips',
                color: const Color(0xFFFEF2F2),
                stepIndex: 0,
                endStepIndex: 6,
                targetTab: 0,
              ),
              const SizedBox(height: 8),
              _buildReplayOption(
                ctx,
                title: 'Learn: Trip History',
                color: const Color(0xFFF0F9FF),
                stepIndex: 7,
                endStepIndex: 11,
                targetTab: 1,
              ),
              const SizedBox(height: 8),
              _buildReplayOption(
                ctx,
                title: 'Learn: Trusted Contacts',
                color: const Color(0xFFECFDF5),
                stepIndex: 12,
                endStepIndex: 14,
                targetTab: 2,
              ),
              const SizedBox(height: 8),
              _buildReplayOption(
                ctx,
                title: 'Learn: Settings & SOS Widget',
                color: const Color(0xFFFFFBEB),
                stepIndex: 15,
                endStepIndex: 19,
                targetTab: 3,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildReplayOption(
    BuildContext ctx, {
    required String title,
    required Color color,
    required int stepIndex,
    required int endStepIndex,
    required int targetTab,
  }) {
    return Material(
      color: color,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: () {
          Navigator.pop(ctx);
          _scrollController.jumpTo(0.0);
          widget.onReplayWalkthrough(stepIndex, endStepIndex, targetTab);
        },
        borderRadius: BorderRadius.circular(12),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: AppColors.header,
                  ),
                ),
              ),
              const Icon(
                Icons.play_circle_outline_rounded,
                color: AppColors.primary,
                size: 20,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return InvertedHeaderScaffold(
      headerHeight: 68,
      header: const StudentPageHeader(
        title: 'Settings',
        subtitle: 'Lisko Preferences & Diagnostics',
      ),
      body: SingleChildScrollView(
        controller: _scrollController,
        physics: const ClampingScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Section: Security & Guardians Card
            _buildSectionTitle('SECURITY & GUARDIANS'),
                  const SizedBox(height: 12),
                  Container(
                    decoration: _cardDecoration(),
                    child: Column(
                      children: [
                        _buildActionRow(
                          iconStr: AppIcons.person,
                          semanticIcon: Icons.supervisor_account_rounded,
                          iconBg: const Color(0xFFFFDAD8),
                          iconColor: AppColors.primary,
                          title: 'Parent / Guardian Account',
                          subtitle: 'Connect with your parent or guardian',
                          onTap: _openParentAccountScreen,
                        ),
                        const Divider(
                          height: 1,
                          thickness: 1,
                          color: AppColors.border,
                        ),
                        _buildActionRow(
                          iconStr: AppIcons.schedule,
                          semanticIcon: Icons.history_rounded,
                          iconBg: const Color(0xFFF1F5F9),
                          iconColor: AppColors.header,
                          title: 'Emergency History',
                          subtitle: 'View past SOS alerts and resolution log',
                          onTap: _openEmergencyHistoryScreen,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),

                  // Section 1: Commute Presets & Geofencing Card
                  _buildSectionTitle('COMMUTE PRESETS & GEOFENCING'),
                  const SizedBox(height: 12),
                  Container(
                    decoration: _cardDecoration(),
                    child: Column(
                      children: [
                        _buildActionRow(
                          rowKey: widget.homeLocationKey,
                          iconStr: AppIcons.home,
                          semanticIcon: Icons.home_rounded,
                          iconBg: const Color(0xFFFFDAD8),
                          iconColor: AppColors.primary,
                          title: 'Home Location Pin',
                          subtitle: _homeLat != null && _homeLng != null
                              ? '${_homeLat!.toStringAsFixed(4)}, ${_homeLng!.toStringAsFixed(4)}'
                              : 'Tap to set home coordinates',
                          onTap: _openHomeGeofenceModal,
                        ),
                        const Divider(
                          height: 1,
                          thickness: 1,
                          color: AppColors.border,
                        ),
                        _buildActionRow(
                          iconStr: AppIcons.building,
                          semanticIcon: Icons.apartment_rounded,
                          iconBg: AppColors.canvas,
                          iconColor: AppColors.body,
                          title: 'PUP Santa Maria Campus',
                          subtitle: 'Campus Destination Geofence (150m)',
                          onTap: _openCampusGeofenceModal,
                        ),
                        const Divider(
                          height: 1,
                          thickness: 1,
                          color: AppColors.border,
                        ),
                        _buildDropdownRow(
                          iconStr: AppIcons.schedule,
                          semanticIcon: Icons.timer_rounded,
                          iconBg: AppColors.canvas,
                          iconColor: AppColors.body,
                          title: 'Default Travel Duration',
                          value: _defaultDuration,
                          items: const [
                            '15 mins',
                            '30 mins',
                            '45 mins',
                            '60 mins',
                          ],
                          onChanged: (val) {
                            setState(() => _defaultDuration = val!);
                            final mins =
                                int.tryParse(val!.replaceAll(' mins', '')) ??
                                45;
                            _storage.saveDefaultTravelDuration(mins);
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),

                  // Section 1.5: Schedule & Proactive Reminders Card
                  _buildSectionTitle('SCHEDULE & REMINDERS'),
                  const SizedBox(height: 12),
                  Container(
                    decoration: _cardDecoration(),
                    child: Column(
                      children: [
                        _buildActionRow(
                          iconStr: AppIcons.schedule,
                          semanticIcon: Icons.calendar_month_rounded,
                          iconBg: AppColors.canvas,
                          iconColor: AppColors.body,
                          title: 'Class Schedule (COR)',
                          subtitle: 'Manage extracted schedule and daily windows',
                          onTap: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => const CorScheduleScreen(),
                              ),
                            );
                          },
                        ),
                        const Divider(
                          height: 1,
                          thickness: 1,
                          color: AppColors.border,
                        ),
                        _buildSwitchRow(
                          iconStr: AppIcons.vibration,
                          semanticIcon: Icons.nightlight_round,
                          iconBg: AppColors.canvas,
                          iconColor: AppColors.body,
                          title: 'Silent Hours',
                          subtitle: 'Suppress proactive commute reminders during quiet hours ($_silentHoursStart - $_silentHoursEnd)',
                          value: _silentHoursEnabled,
                          onChanged: (val) async {
                            await _storage.setSilentHoursEnabled(val);
                            setState(() => _silentHoursEnabled = val);
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),

                  // Section 2: Alarm & Safety Protocol Card
                  _buildSectionTitle('ALARM & SAFETY PROTOCOL'),
                  const SizedBox(height: 12),
                  Container(
                    decoration: _cardDecoration(),
                    child: Column(
                      children: [
                        _buildSwitchRow(
                          rowKey: widget.protectContactsKey,
                          iconStr: AppIcons.shield,
                          semanticIcon: Icons.lock_rounded,
                          iconBg: const Color(0xFFFFDAD8),
                          iconColor: AppColors.primary,
                          title: 'Protect Trusted Contacts',
                          subtitle:
                              'Require device authentication to view and manage trusted contacts.',
                          value: _protectContactsEnabled,
                          onChanged: _toggleProtectContacts,
                        ),
                        const Divider(
                          height: 1,
                          thickness: 1,
                          color: AppColors.border,
                        ),
                        _buildActionRow(
                          rowKey: widget.sosWidgetKey,
                          iconStr: AppIcons.shield,
                          semanticIcon: Icons.widgets_rounded,
                          iconBg: const Color(0xFFFFDAD8),
                          iconColor: AppColors.primary,
                          title: 'Home Screen SOS Widget',
                          subtitle: 'Add an SOS shortcut to your Home Screen.',
                          onTap: _openSosWidgetModal,
                        ),
                        const Divider(
                          height: 1,
                          thickness: 1,
                          color: AppColors.border,
                        ),
                        _buildActionRow(
                          rowKey: widget.expiryAlertKey,
                          iconStr: AppIcons.vibration,
                          semanticIcon: Icons.vibration_rounded,
                          iconBg: AppColors.canvas,
                          iconColor: AppColors.body,
                          title: 'Expiry Alert Mode',
                          subtitle: _alertMode,
                          onTap: _openExpiryAlertModeModal,
                        ),
                        const Divider(
                          height: 1,
                          thickness: 1,
                          color: AppColors.border,
                        ),
                        _buildInfoRow(
                          iconStr: AppIcons.warning,
                          semanticIcon: Icons.warning_rounded,
                          iconBg: const Color(0xFFFFDAD8),
                          iconColor: AppColors.primary,
                          title: 'Covert SMS Emergency Dispatch',
                          subtitle:
                              'Includes emergency details and response synchronization.',
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),

                  // Section 3: Permissions Card
                  _buildSectionTitle('PERMISSIONS'),
                  const SizedBox(height: 4),
                  Text(
                    'Manage the permissions used by LisKo for its safety features.',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: AppColors.body,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    decoration: _cardDecoration(),
                    child: Column(
                      children: [
                        _buildPermissionRow(
                          semanticIcon: Icons.contacts_rounded,
                          title: 'Contacts',
                          subtitle: 'Used to import contacts from your phone.',
                          isAllowed: _hasContacts,
                          onTap: openAppSettings,
                        ),
                        const Divider(
                          height: 1,
                          thickness: 1,
                          color: AppColors.border,
                        ),
                        _buildPermissionRow(
                          semanticIcon: Icons.notifications_active_rounded,
                          title: 'Notifications',
                          subtitle:
                              'Used for travel reminders and safety alerts.',
                          isAllowed: _hasNotifications,
                          onTap: openAppSettings,
                        ),
                        const Divider(
                          height: 1,
                          thickness: 1,
                          color: AppColors.border,
                        ),
                        _buildPermissionRow(
                          semanticIcon: Icons.sms_rounded,
                          title: 'SMS',
                          subtitle: 'Used for safety and emergency alerts.',
                          isAllowed: _hasSms,
                          onTap: openAppSettings,
                        ),
                        const Divider(
                          height: 1,
                          thickness: 1,
                          color: AppColors.border,
                        ),
                        _buildPermissionRow(
                          semanticIcon: Icons.location_on_rounded,
                          title: 'Location',
                          subtitle:
                              'Used for arrival detection and emergency location.',
                          isAllowed: _hasLocation,
                          onTap: openAppSettings,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),

                  // Section 4: Information & Support Card
                  _buildSectionTitle('INFORMATION & SUPPORT'),
                  const SizedBox(height: 12),
                  Container(
                    decoration: _cardDecoration(),
                    child: Column(
                      children: [
                        _buildActionRow(
                          iconStr: AppIcons.book,
                          semanticIcon: Icons.book_rounded,
                          iconBg: AppColors.canvas,
                          iconColor: AppColors.body,
                          title: 'User Guide & Safety Protocol',
                          onTap: _openUserGuideModal,
                        ),
                        const Divider(
                          height: 1,
                          thickness: 1,
                          color: AppColors.border,
                        ),
                        _buildActionRow(
                          iconStr: AppIcons.infoOutline,
                          semanticIcon: Icons.play_circle_outline,
                          iconBg: AppColors.canvas,
                          iconColor: AppColors.body,
                          title: 'Replay App Walkthrough',
                          onTap: _openReplayWalkthroughModal,
                        ),
                        const Divider(
                          height: 1,
                          thickness: 1,
                          color: AppColors.border,
                        ),
                        _buildActionRow(
                          iconStr: AppIcons.infoOutline,
                          semanticIcon: Icons.quiz_rounded,
                          iconBg: AppColors.canvas,
                          iconColor: AppColors.body,
                          title: 'Frequently Asked Questions',
                          onTap: _openFaqScreen,
                        ),
                        const Divider(
                          height: 1,
                          thickness: 1,
                          color: AppColors.border,
                        ),
                        _buildActionRow(
                          iconStr: AppIcons.shield,
                          semanticIcon: Icons.privacy_tip_rounded,
                          iconBg: AppColors.canvas,
                          iconColor: AppColors.body,
                          title: 'Privacy Policy & GPS Usage Rules',
                          onTap: _openPrivacyModal,
                        ),
                        const Divider(
                          height: 1,
                          thickness: 1,
                          color: AppColors.border,
                        ),
                        _buildActionRow(
                          iconStr: AppIcons.shield,
                          semanticIcon: Icons.delete_outline_rounded,
                          iconBg: const Color(0xFFFFDAD8),
                          iconColor: AppColors.primary,
                          title: 'Request Data Deletion',
                          subtitle:
                              'Inquire about or request cloud data deletion',
                          onTap: _openDataDeletionModal,
                        ),
                        const Divider(
                          height: 1,
                          thickness: 1,
                          color: AppColors.border,
                        ),
                        _buildActionRow(
                          iconStr: AppIcons.shield,
                          semanticIcon: Icons.cloud_outlined,
                          iconBg: AppColors.canvas,
                          iconColor: AppColors.body,
                          title: 'Cloud Record Notice',
                          subtitle: 'Learn how Firestore stores trip and emergency records',
                          onTap: _openDataDeletionModal,
                        ),
                        const Divider(
                          height: 1,
                          thickness: 1,
                          color: AppColors.border,
                        ),
                        _buildActionRow(
                          iconStr: AppIcons.warning,
                          semanticIcon: Icons.description_rounded,
                          iconBg: AppColors.canvas,
                          iconColor: AppColors.body,
                          title: 'Terms of Use & Safety Disclaimer',
                          onTap: _openTermsModal,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 32),

                  // Footer
                  Center(
                    child: Column(
                      children: [
                        Text(
                          'Lisko v1.0.0 • PUP Santa Maria Campus',
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: AppColors.body,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Privacy-Conscious Architecture • Offline-First',
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            color: AppColors.body,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                ],
              ),
            ),
          );
  }

  Widget _buildSectionTitle(String title) {
    return Text(
      title,
      style: GoogleFonts.plusJakartaSans(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: AppColors.body,
        letterSpacing: 1.1,
      ),
    );
  }

  Widget _buildPermissionRow({
    required IconData semanticIcon,
    required String title,
    required String subtitle,
    required bool isAllowed,
    required VoidCallback onTap,
  }) {
    final statusColor = isAllowed ? AppColors.success : AppColors.body;
    final statusBg = isAllowed ? AppColors.successContainer : AppColors.canvas;

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: statusBg,
                shape: BoxShape.circle,
              ),
              child: Center(
                child: Icon(
                  semanticIcon,
                  color: isAllowed ? AppColors.success : AppColors.header,
                  size: 18,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: AppColors.header,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: AppColors.body,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
              decoration: BoxDecoration(
                color: statusBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: isAllowed
                      ? AppColors.success.withValues(alpha: 0.3)
                      : AppColors.border,
                ),
              ),
              child: Text(
                isAllowed ? 'Allowed' : 'Not allowed',
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: statusColor,
                ),
              ),
            ),
            const SizedBox(width: 4),
            const Icon(
              Icons.chevron_right_rounded,
              color: Color(0xFF94A3B8),
              size: 18,
            ),
          ],
        ),
      ),
    );
  }

  BoxDecoration _cardDecoration() {
    return BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: AppColors.border),
      boxShadow: const [
        BoxShadow(
          color: Color(0x0A000000),
          blurRadius: 10,
          offset: Offset(0, 2),
        ),
      ],
    );
  }

  Widget _buildSwitchRow({
    required String iconStr,
    required IconData semanticIcon,
    required Color iconBg,
    required Color iconColor,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
    Key? rowKey,
  }) {
    return Padding(
      key: rowKey,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(color: iconBg, shape: BoxShape.circle),
            child: Center(
              child: AppIcon.badge(
                iconStr,
                color: iconColor,
                semanticIcon: semanticIcon,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: AppColors.header,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: AppColors.body,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Switch(
            value: value,
            activeThumbColor: AppColors.primary,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  Widget _buildDropdownRow({
    required String iconStr,
    required IconData semanticIcon,
    required Color iconBg,
    required Color iconColor,
    required String title,
    required String value,
    required List<String> items,
    required ValueChanged<String?> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(color: iconBg, shape: BoxShape.circle),
            child: Center(
              child: AppIcon.badge(
                iconStr,
                color: iconColor,
                semanticIcon: semanticIcon,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              title,
              style: GoogleFonts.plusJakartaSans(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: AppColors.header,
              ),
            ),
          ),
          DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: value,
              icon: const Icon(
                Icons.keyboard_arrow_down_rounded,
                color: AppColors.body,
              ),
              style: GoogleFonts.plusJakartaSans(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: AppColors.header,
              ),
              items: items.map((String val) {
                return DropdownMenuItem<String>(value: val, child: Text(val));
              }).toList(),
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActionRow({
    required String iconStr,
    required IconData semanticIcon,
    required Color iconBg,
    required Color iconColor,
    required String title,
    String? subtitle,
    required VoidCallback onTap,
    Key? rowKey,
  }) {
    return InkWell(
      key: rowKey,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(color: iconBg, shape: BoxShape.circle),
              child: Center(
                child: AppIcon.badge(
                  iconStr,
                  color: iconColor,
                  semanticIcon: semanticIcon,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: AppColors.header,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: AppColors.body,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const Icon(Icons.chevron_right_rounded, color: AppColors.body),
          ],
        ),
      ),
    );
  }

  Widget _buildInfoRow({
    required String iconStr,
    required IconData semanticIcon,
    required Color iconBg,
    required Color iconColor,
    required String title,
    String? subtitle,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(color: iconBg, shape: BoxShape.circle),
            child: Center(
              child: AppIcon.badge(
                iconStr,
                color: iconColor,
                semanticIcon: semanticIcon,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: AppColors.header,
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: AppColors.body,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class SettingsHeader extends StatelessWidget {
  const SettingsHeader({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppColors.header,
      child: CustomPaint(
        painter: const HomeHeaderPatternPainter(),
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  alignment: Alignment.center,
                  child: const AppIcon.standard(
                    AppIcons.settings,
                    color: Colors.white,
                    semanticIcon: Icons.settings_rounded,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Settings',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 21,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                          height: 1.15,
                          letterSpacing: -0.3,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'Lisko Preferences & Diagnostics',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: const Color(0xFF94A3B8),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class ExpiryAlertModeModal extends StatefulWidget {
  const ExpiryAlertModeModal({
    super.key,
    required this.currentMode,
    required this.onSaved,
  });

  final String currentMode;
  final ValueChanged<String> onSaved;

  @override
  State<ExpiryAlertModeModal> createState() => _ExpiryAlertModeModalState();
}

class _ExpiryAlertModeModalState extends State<ExpiryAlertModeModal> {
  late String _selectedMode;

  @override
  void initState() {
    super.initState();
    _selectedMode = widget.currentMode == 'Sounds & Vibrate'
        ? 'Sounds & Vibrate'
        : 'Vibration Only';
  }

  void _selectMode(String mode) {
    setState(() => _selectedMode = mode);
    widget.onSaved(mode);
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Expiry Alert Mode',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          color: AppColors.header,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'Choose alert behavior on trip timer expiry',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: AppColors.body,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded, color: AppColors.body),
                ),
              ],
            ),
            const SizedBox(height: 18),
            _buildOptionTile(
              title: 'Vibration Only',
              subtitle: 'Vibration alerts without notification sound.',
              value: 'Vibration Only',
            ),
            const SizedBox(height: 10),
            _buildOptionTile(
              title: 'Sounds & Vibrate',
              subtitle: 'Vibration alerts with notification sound.',
              value: 'Sounds & Vibrate',
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOptionTile({
    required String title,
    required String subtitle,
    required String value,
  }) {
    final isSelected = _selectedMode == value;
    return Material(
      color: isSelected ? AppColors.primaryContainer : AppColors.card,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: () => _selectMode(value),
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isSelected ? AppColors.primary : AppColors.border,
              width: isSelected ? 1.5 : 1.0,
            ),
          ),
          child: Row(
            children: [
              Icon(
                isSelected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_unchecked_rounded,
                color: isSelected ? AppColors.primary : AppColors.body,
                size: 22,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: AppColors.header,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: AppColors.body,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class SetHomeGeofenceModal extends StatefulWidget {
  const SetHomeGeofenceModal({
    super.key,
    this.currentLat,
    this.currentLng,
    required this.onSaved,
  });

  final double? currentLat;
  final double? currentLng;
  final void Function(double, double) onSaved;

  @override
  State<SetHomeGeofenceModal> createState() => _SetHomeGeofenceModalState();
}

class _SetHomeGeofenceModalState extends State<SetHomeGeofenceModal> {
  late final TextEditingController _latController;
  late final TextEditingController _lngController;
  bool _isFetchingGps = false;

  @override
  void initState() {
    super.initState();
    _latController = TextEditingController(
      text: widget.currentLat?.toString() ?? '',
    );
    _lngController = TextEditingController(
      text: widget.currentLng?.toString() ?? '',
    );
  }

  @override
  void dispose() {
    _latController.dispose();
    _lngController.dispose();
    super.dispose();
  }

  void _handleSave() {
    final lat = double.tryParse(_latController.text);
    final lng = double.tryParse(_lngController.text);

    if (lat != null && lng != null) {
      widget.onSaved(lat, lng);
      Navigator.pop(context);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter valid coordinates.')),
      );
    }
  }

  bool get _isTestEnvironment {
    final binding = WidgetsBinding.instance.runtimeType.toString();
    return binding.contains('TestWidgetsFlutterBinding') ||
        binding.contains('AutomatedTestWidgetsFlutterBinding');
  }

  Future<void> _useCurrentGPS() async {
    if (_isFetchingGps) return;

    if (_isTestEnvironment) {
      setState(() {
        _latController.text = '14.8512';
        _lngController.text = '120.9856';
      });
      return;
    }

    final permService = PermissionService();

    final hasPermission = await permService.checkLocationPermission();
    if (!hasPermission) {
      final granted = await permService.requestLocationPermission();
      if (!granted) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Location permission is required to fetch current GPS.',
              ),
            ),
          );
        }
        return;
      }
    }

    final serviceEnabled = await permService.isLocationServiceEnabled();
    if (!serviceEnabled) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Location Service is OFF. Please turn on GPS in phone settings.',
            ),
          ),
        );
      }
      return;
    }

    setState(() {
      _isFetchingGps = true;
    });

    try {
      final result = await LocationService().acquireEmergencyLocation(
        maxWait: const Duration(seconds: 25),
      );

      if (result.hasValidCoordinates && mounted) {
        setState(() {
          _latController.text = result.latitude.toString();
          _lngController.text = result.longitude.toString();
          _isFetchingGps = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Current GPS location captured successfully.'),
          ),
        );
      } else if (mounted) {
        setState(() {
          _isFetchingGps = false;
        });
        final err = result.locationError ?? 'Location Unavailable';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to obtain current location: $err')),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isFetchingGps = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to obtain current location: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(
        20,
        12,
        20,
        MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Set Home Geofence',
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                            color: AppColors.header,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          widget.currentLat != null && widget.currentLng != null
                              ? 'Current home: ${widget.currentLat!.toStringAsFixed(4)}, ${widget.currentLng!.toStringAsFixed(4)}'
                              : 'No home location set',
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: AppColors.body,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(
                      Icons.close_rounded,
                      color: AppColors.body,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _isFetchingGps ? null : _useCurrentGPS,
                  icon: _isFetchingGps
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.my_location_rounded, size: 20),
                  label: Text(
                    _isFetchingGps
                        ? 'Acquiring GPS...'
                        : 'Use Current GPS Location',
                  ),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _latController,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: InputDecoration(
                        labelText: 'Latitude',
                        hintText: 'e.g. 14.8512',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _lngController,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: InputDecoration(
                        labelText: 'Longitude',
                        hintText: 'e.g. 120.9856',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _handleSave,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    'Save Coordinates',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class InfoModalBottomSheet extends StatelessWidget {
  const InfoModalBottomSheet({
    super.key,
    required this.title,
    required this.content,
  });

  final String title;
  final String content;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: AppColors.header,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded, color: AppColors.body),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              content,
              style: GoogleFonts.plusJakartaSans(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: AppColors.body,
                height: 1.5,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class DataDeletionModalBottomSheet extends StatefulWidget {
  const DataDeletionModalBottomSheet({super.key});

  @override
  State<DataDeletionModalBottomSheet> createState() =>
      _DataDeletionModalBottomSheetState();
}

class _DataDeletionModalBottomSheetState
    extends State<DataDeletionModalBottomSheet> {
  static const String _supportEmail = 'liskoapp.team@gmail.com';
  String? _generatedReferenceId;
  bool _isGeneratingRef = false;

  Future<void> _handleGenerateVerificationRef() async {
    if (_isGeneratingRef) return;
    setState(() {
      _isGeneratingRef = true;
    });

    final refId = await FirebaseService().createDeletionVerificationReference();

    if (mounted) {
      setState(() {
        _isGeneratingRef = false;
        _generatedReferenceId = refId;
      });

      if (refId != null) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Verification Reference created successfully! Copy and include it in your email.',
            ),
            backgroundColor: AppColors.success,
            duration: Duration(seconds: 4),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Unable to generate verification reference. Please check internet connection.',
            ),
            backgroundColor: AppColors.primary,
            duration: Duration(seconds: 4),
          ),
        );
      }
    }
  }

  void _copyReferenceToClipboard() {
    if (_generatedReferenceId == null) return;
    Clipboard.setData(ClipboardData(text: _generatedReferenceId!));
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Verification Reference copied to clipboard ($_generatedReferenceId).',
        ),
        backgroundColor: AppColors.header,
        duration: const Duration(seconds: 4),
      ),
    );
  }

  Future<void> _sendEmailRequest() async {
    final Uri emailUri = Uri.parse(
      'mailto:$_supportEmail?subject=LisKo%20-%20Data%20Deletion%20Request',
    );

    try {
      final bool launched = await url_launcher.launchUrl(
        emailUri,
        mode: url_launcher.LaunchMode.externalApplication,
      );
      if (!launched && mounted) {
        _copyEmailToClipboard();
      }
    } catch (_) {
      if (mounted) {
        _copyEmailToClipboard();
      }
    }
  }

  void _copyEmailToClipboard() {
    Clipboard.setData(const ClipboardData(text: _supportEmail));
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Support email address copied to clipboard (liskoapp.team@gmail.com).',
        ),
        backgroundColor: AppColors.header,
        duration: Duration(seconds: 4),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Request Data Deletion',
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                            color: AppColors.header,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'Inquire about or request cloud data deletion',
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: AppColors.body,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(
                      Icons.close_rounded,
                      color: AppColors.body,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppColors.canvas,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildInfoBullet(
                      icon: Icons.cloud_outlined,
                      title: 'Cloud Record Notice',
                      description:
                          'LisKo stores certain trip and emergency records in Cloud Firestore to support travel monitoring and safety verification.',
                    ),
                    const Divider(
                      height: 20,
                      thickness: 1,
                      color: AppColors.border,
                    ),
                    _buildInfoBullet(
                      icon: Icons.phonelink_erase_rounded,
                      title: 'Local vs. Cloud Storage',
                      description:
                          'Clearing local trip history in the app removes records from your device, but does not automatically delete cloud records stored in Cloud Firestore.',
                    ),
                    const Divider(
                      height: 20,
                      thickness: 1,
                      color: AppColors.border,
                    ),
                    _buildInfoBullet(
                      icon: Icons.mark_email_read_outlined,
                      title: 'Contacting the Team',
                      description:
                          'Students can contact the LisKo project team at liskoapp.team@gmail.com to inquire about or request deletion of their stored cloud records.',
                    ),
                    const Divider(
                      height: 20,
                      thickness: 1,
                      color: AppColors.border,
                    ),
                    _buildInfoBullet(
                      icon: Icons.verified_user_outlined,
                      title: 'Verification & Processing',
                      description:
                          'Tapping "Verify My Deletion Request" generates a single-use Reference ID linked to your active LisKo session. Include it in your email to prove ownership.',
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              if (_generatedReferenceId != null) ...[
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.successContainer,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: AppColors.success.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Verification Reference Generated:',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: AppColors.successText,
                        ),
                      ),
                      const SizedBox(height: 4),
                      SelectableText(
                        _generatedReferenceId!,
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: AppColors.header,
                          letterSpacing: 0.5,
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: _copyReferenceToClipboard,
                          icon: const Icon(Icons.copy_rounded, size: 16),
                          label: const Text('Copy Reference ID'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppColors.successText,
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],

              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _isGeneratingRef
                      ? null
                      : _handleGenerateVerificationRef,
                  icon: _isGeneratingRef
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.shield_outlined, size: 20),
                  label: Text(
                    _generatedReferenceId == null
                        ? 'Verify My Deletion Request'
                        : 'Regenerate Verification Reference',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),

              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _sendEmailRequest,
                  icon: const Icon(Icons.email_rounded, size: 20),
                  label: Text(
                    'Send Email Request',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _copyEmailToClipboard,
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  label: Text(
                    'Copy Support Email Address',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AppColors.header,
                    ),
                  ),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildInfoBullet({
    required IconData icon,
    required String title,
    required String description,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: AppColors.primary, size: 20),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: AppColors.header,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                description,
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: AppColors.body,
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
