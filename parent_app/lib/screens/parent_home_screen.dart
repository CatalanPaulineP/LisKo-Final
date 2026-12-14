import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';

import '../models/parent_demo_data.dart';
import '../services/parent_emergency_lifecycle_service.dart';
import '../services/parent_fcm_service.dart';
import '../services/parent_linking_service.dart';
import '../services/parent_profile_service.dart';
import '../services/parent_quick_response_service.dart';
import '../services/parent_student_data_service.dart';
import '../theme/app_theme.dart';
import '../widgets/activity_detail_sheet.dart';
import '../widgets/inverted_header_scaffold.dart';
import '../widgets/parent_bottom_navigation.dart';
import '../widgets/student_status_card.dart';
import '../widgets/ui_helpers.dart';
import 'emergency_details_screen.dart';
import 'emergency_screen.dart';
import 'history_screen.dart';
import 'link_student_screen.dart';
import 'parent_profile_screen.dart';
import 'parent_settings_screen.dart';
import 'updates_screen.dart';

class ParentHomeScreen extends StatefulWidget {
  const ParentHomeScreen({
    required this.uid,
    this.profileService,
    this.linkingService,
    this.studentDataService,
    this.emergencyLifecycleService,
    this.quickResponseService,
    this.fcmService,
    super.key,
  });

  final String uid;
  final ParentProfileService? profileService;
  final ParentLinkingService? linkingService;
  final ParentStudentDataService? studentDataService;
  final ParentEmergencyLifecycleService? emergencyLifecycleService;
  final ParentQuickResponseService? quickResponseService;
  final ParentFcmService? fcmService;

  @override
  State<ParentHomeScreen> createState() => _ParentHomeScreenState();
}

class _ParentHomeScreenState extends State<ParentHomeScreen>
    with WidgetsBindingObserver {
  late final ParentProfileService _profileService =
      widget.profileService ?? ParentProfileService();
  late final ParentLinkingService _linkingService =
      widget.linkingService ?? ParentLinkingService();
  late final ParentStudentDataService _studentDataService =
      widget.studentDataService ?? ParentStudentDataService();
  late final ParentEmergencyLifecycleService _emergencyLifecycleService =
      widget.emergencyLifecycleService ?? ParentEmergencyLifecycleService();
  late final ParentQuickResponseService _quickResponseService =
      widget.quickResponseService ?? ParentQuickResponseService();
  late final ParentFcmService? _fcmService = widget.fcmService ??
      (Firebase.apps.isNotEmpty ? ParentFcmService() : null);

  ParentProfileData? _confirmedProfile;
  ParentProfileData? _cachedFallbackProfile;
  String? _lastProfileLoadError;

  // Real-time linking & authorized Student state
  StreamSubscription<ParentLinksSnapshot>? _linksSub;
  StreamSubscription<LinkedStudentsSnapshot>? _studentsSub;
  StreamSubscription<StudentDataSnapshot<StudentTripRecord>>? _tripsSub;
  StreamSubscription<StudentDataSnapshot<StudentEmergencyRecord>>?
  _emergenciesSub;
  StreamSubscription<StudentDataSnapshot<ParentEmergencyCaseRecord>>?
  _emergencyCasesSub;
  Timer? _expiryTicker;

  ParentLinksSnapshot _linksSnapshot = const ParentLinksSnapshot(links: []);
  LinkedStudentsSnapshot _studentsSnapshot = const LinkedStudentsSnapshot(
    students: [],
  );
  String? _selectedStudentUid;
  String? _subscribedStudentUid;
  StudentDataSnapshot<StudentTripRecord>? _tripsSnapshot;
  StudentDataSnapshot<StudentEmergencyRecord>? _emergenciesSnapshot;
  StudentDataSnapshot<ParentEmergencyCaseRecord>? _emergencyCasesSnapshot;
  final ValueNotifier<StudentDataSnapshot<ParentEmergencyCaseRecord>?>
  _emergencyCasesNotifier =
      ValueNotifier<StudentDataSnapshot<ParentEmergencyCaseRecord>?>(null);
  bool _isRefreshingRevocation = false;
  bool _isRefreshingLifecycle = false;
  String? _streamError;

  // Local notification preferences
  bool _tripNotificationsEnabled = true;
  bool _arrivalNotificationsEnabled = true;
  bool _emergencyNotificationsEnabled = true;

  int _selectedIndex = 0;
  bool _isNavigating = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadParentProfile();
    _startRealtimeListeners();
    _fcmService?.setIntentListener(_handleNotificationIntent);
    _expiryTicker = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted &&
          _linksSnapshot.links.any(
            (l) => l.status == ParentLinkStatus.pending,
          )) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _fcmService?.setIntentListener(null);
    _expiryTicker?.cancel();
    _linksSub?.cancel();
    _studentsSub?.cancel();
    _tripsSub?.cancel();
    _emergenciesSub?.cancel();
    _emergencyCasesSub?.cancel();
    _emergencyCasesNotifier.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshOnResumeOrNotification());
    }
  }

  Future<void> _refreshOnResumeOrNotification() async {
    if (_isRefreshingLifecycle || !mounted) return;
    _isRefreshingLifecycle = true;
    try {
      await _refreshLinkingStateFromServer();
      final selectedUid = _selectedStudent?.studentUid;
      if (mounted && selectedUid != null && selectedUid.isNotEmpty) {
        _syncStudentDataSubscriptions();
      }
    } finally {
      _isRefreshingLifecycle = false;
    }
  }

  void _startRealtimeListeners() {
    _linksSub?.cancel();
    _linksSub = _linkingService.watchAccountLinks().listen(
      (snapshot) {
        if (!mounted) return;
        setState(() {
          _linksSnapshot = snapshot;
          _streamError = null;
          _reconcileSelectedStudent();
        });
      },
      onError: (_) {
        if (!mounted) return;
        setState(() {
          _streamError =
              'Unable to sync student connection status right now.';
        });
      },
    );

    _studentsSub?.cancel();
    _studentsSub = _linkingService.watchLinkedStudents().listen(
      (snapshot) {
        if (!mounted) return;
        setState(() {
          _studentsSnapshot = snapshot;
          _streamError = null;
          _reconcileSelectedStudent();
        });
      },
      onError: (_) {
        if (!mounted) return;
        setState(() {
          _streamError = 'Unable to load linked student profiles right now.';
        });
      },
    );
  }

  /// Returns only Students authorized via `students` query AND active link
  /// (never exposes Student data for pending, rejected, expired, or unlinked pairs).
  List<LinkedStudentProfile> get _activeLinkedStudents {
    final activeLinkStudentUids = _linksSnapshot.activeLinks
        .map((l) => l.studentUid)
        .toSet();
    if (_linksSnapshot.links.isNotEmpty) {
      return _studentsSnapshot.students
          .where((s) => activeLinkStudentUids.contains(s.studentUid))
          .toList();
    }
    return _studentsSnapshot.students;
  }

  Map<String, String> get _activePairIdsByStudentUid {
    final map = <String, String>{};
    for (final link in _linksSnapshot.activeLinks) {
      map[link.studentUid] = link.pairId;
    }
    return map;
  }

  void _reconcileSelectedStudent() {
    final active = _activeLinkedStudents;
    if (active.isEmpty) {
      _selectedStudentUid = null;
      _syncStudentDataSubscriptions();
      return;
    }
    final stillExists = active.any((s) => s.studentUid == _selectedStudentUid);
    if (!stillExists) {
      _selectedStudentUid = active.first.studentUid;
    }
    _syncStudentDataSubscriptions();
  }

  void _selectStudent(String studentUid) {
    if (_selectedStudentUid == studentUid) return;
    setState(() {
      _selectedStudentUid = studentUid;
      _syncStudentDataSubscriptions();
    });
  }

  /// Cancels previous Student data streams, clears in-memory data immediately
  /// (preventing stale cross-Student leakage), and subscribes to the newly
  /// selected active Student when present.
  void _syncStudentDataSubscriptions() {
    final targetUid = _selectedStudent?.studentUid;
    if (targetUid == _subscribedStudentUid) return;

    _tripsSub?.cancel();
    _tripsSub = null;
    _emergenciesSub?.cancel();
    _emergenciesSub = null;
    _emergencyCasesSub?.cancel();
    _emergencyCasesSub = null;

    _subscribedStudentUid = targetUid;
    _tripsSnapshot = null;
    _emergenciesSnapshot = null;
    _emergencyCasesSnapshot = null;
    _emergencyCasesNotifier.value = null;

    if (targetUid == null) return;

    _tripsSnapshot = StudentDataSnapshot<StudentTripRecord>.loading(
      studentUid: targetUid,
    );
    _emergenciesSnapshot = StudentDataSnapshot<StudentEmergencyRecord>.loading(
      studentUid: targetUid,
    );
    _emergencyCasesSnapshot =
        StudentDataSnapshot<ParentEmergencyCaseRecord>.loading(
          studentUid: targetUid,
        );
    _emergencyCasesNotifier.value = _emergencyCasesSnapshot;

    _tripsSub = _studentDataService
        .watchStudentTrips(targetUid)
        .listen((snapshot) {
          if (!mounted ||
              _subscribedStudentUid != targetUid ||
              snapshot.studentUid != targetUid) {
            return;
          }
          setState(() {
            _tripsSnapshot = snapshot;
          });
          if (snapshot.isPermissionDenied) {
            _handlePermissionDeniedRevocation();
          }
        });

    _emergenciesSub = _studentDataService
        .watchStudentEmergencyEvents(targetUid)
        .listen((snapshot) {
          if (!mounted ||
              _subscribedStudentUid != targetUid ||
              snapshot.studentUid != targetUid) {
            return;
          }
          setState(() {
            _emergenciesSnapshot = snapshot;
          });
          if (snapshot.isPermissionDenied) {
            _handlePermissionDeniedRevocation();
          }
        });

    _emergencyCasesSub = _emergencyLifecycleService
        .watchStudentEmergencyCases(targetUid)
        .listen((snapshot) {
          if (!mounted ||
              _subscribedStudentUid != targetUid ||
              snapshot.studentUid != targetUid) {
            return;
          }
          _emergencyCasesNotifier.value = snapshot;
          setState(() {
            _emergencyCasesSnapshot = snapshot;
          });
          if (snapshot.isPermissionDenied) {
            _handlePermissionDeniedRevocation();
          }
        });
  }

  Future<void> _handlePermissionDeniedRevocation() async {
    if (_isRefreshingRevocation || !mounted) return;
    _isRefreshingRevocation = true;
    try {
      await _refreshLinkingStateFromServer();
    } finally {
      _isRefreshingRevocation = false;
    }
  }

  /// Matches an immutable `emergency_events` record to its authoritative
  /// `emergency_cases` document using the backend-stored `caseId` / `eventId`
  /// association scoped strictly to the same Student UID.
  ParentEmergencyCaseRecord? _findMatchingCaseForEvent(
    StudentEmergencyRecord event,
  ) {
    final casesSnapshot = _emergencyCasesSnapshot;
    if (casesSnapshot == null || !casesSnapshot.isLoaded) return null;
    for (final caseRecord in casesSnapshot.items) {
      if (_eventMatchesCase(event, caseRecord)) {
        return caseRecord;
      }
    }
    return null;
  }

  Future<void> _openLiveEmergency(StudentEmergencyRecord record) async {
    final selected = _selectedStudent;
    if (selected == null || record.userId != selected.studentUid) return;
    final matchedCase = _findMatchingCaseForEvent(record);
    await _pushPage<void>(
      (_) => EmergencyDetailsScreen.live(
        liveRecord: record,
        studentName: selected.fullName,
        school: selected.campus,
        liveIsFromCache:
            _isOffline || (_emergenciesSnapshot?.isFromCache ?? false),
        liveCaseRecord: matchedCase,
        liveCasesListenable: matchedCase != null
            ? _emergencyCasesNotifier
            : null,
        lifecycleService: matchedCase != null
            ? _emergencyLifecycleService
            : null,
        quickResponseService: matchedCase != null
            ? _quickResponseService
            : null,
        onPermissionDeniedRevocation: _handlePermissionDeniedRevocation,
      ),
    );
  }

  void _handleNotificationIntent(ParentNotificationIntent intent) {
    if (!mounted) return;

    final activeStudents = _activeLinkedStudents;
    if (activeStudents.isEmpty) return;

    LinkedStudentProfile? targetStudent;
    for (final s in activeStudents) {
      if (s.studentUid == intent.studentUid) {
        targetStudent = s;
        break;
      }
    }
    targetStudent ??= activeStudents.first;

    if (targetStudent.studentUid != _selectedStudentUid) {
      _selectStudent(targetStudent.studentUid);
    }

    if (intent.type == ParentNotificationType.emergencySos ||
        intent.type == ParentNotificationType.emergencyTimeout) {
      if (intent.caseId != null && intent.caseId!.isNotEmpty) {
        ParentEmergencyCaseRecord? matchedCase;
        final casesSnapshot = _emergencyCasesSnapshot;
        if (casesSnapshot != null && casesSnapshot.isLoaded) {
          for (final c in casesSnapshot.items) {
            if (c.caseId == intent.caseId) {
              matchedCase = c;
              break;
            }
          }
        }

        matchedCase ??= ParentEmergencyCaseRecord(
          caseId: intent.caseId!,
          eventId: intent.eventId ?? intent.caseId!,
          studentUid: intent.studentUid,
          tripId: intent.tripId ?? '',
          rawEmergencyType: intent.rawType ?? 'SOS',
          emergencyType: intent.type == ParentNotificationType.emergencyTimeout
              ? StudentEmergencyType.timeoutEscalation
              : StudentEmergencyType.sos,
          triggeredAt: DateTime.now(),
          rawStatus: 'new',
          status: ParentEmergencyCaseStatus.newCase,
          tripLockRequired: true,
          createdAt: DateTime.now(),
          updatedAt: DateTime.now(),
        );

        _openLiveEmergencyCase(matchedCase);
      } else {
        setState(() {
          _selectedIndex = 3; // Emergency tab
        });
      }
    } else if (intent.type == ParentNotificationType.safeArrival) {
      if (intent.tripId != null && intent.tripId!.trim().isNotEmpty) {
        _openTripDetailByTripId(intent.tripId!, targetStudent);
      } else {
        setState(() {
          _selectedIndex = 2; // Updates tab
        });
      }
    }
  }

  Future<void> _openTripDetailByTripId(
    String tripId,
    LinkedStudentProfile student,
  ) async {
    final trimmedTripId = tripId.trim();
    if (trimmedTripId.isEmpty) {
      setState(() {
        _selectedIndex = 2;
      });
      return;
    }

    final tripsSnapshot = _tripsSnapshot;
    if (tripsSnapshot != null && tripsSnapshot.isPermissionDenied) {
      _handlePermissionDeniedRevocation();
      return;
    }

    StudentTripRecord? matchedTrip;
    if (tripsSnapshot != null && tripsSnapshot.isLoaded) {
      for (final trip in tripsSnapshot.items) {
        if (trip.id == trimmedTripId && trip.userId == student.studentUid) {
          matchedTrip = trip;
          break;
        }
      }
    }

    if (matchedTrip != null) {
      final tripRecord = TripRecord(
        id: matchedTrip.id,
        destination: matchedTrip.destination,
        startedAt: matchedTrip.startedAt,
        expectedArrival: matchedTrip.derivedExpectedArrivalAt ??
            matchedTrip.startedAt.add(Duration(minutes: matchedTrip.estimatedTravelMinutes)),
        lastLocation: matchedTrip.startLocationDisplayText,
        arrivedAt: matchedTrip.completedAt,
      );

      final update = ParentUpdate(
        id: 'arrival_${matchedTrip.id}',
        title: 'Safe Arrival Confirmed',
        description:
            '${student.fullName} arrived safely at ${matchedTrip.destination}.',
        occurredAt: matchedTrip.completedAt ?? matchedTrip.startedAt,
        isSeen: true,
        tripId: matchedTrip.id,
      );

      await showActivityDetailSheet(
        context,
        update: update,
        studentName: student.fullName,
        trip: tripRecord,
      );
    } else {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Trip details for $trimmedTripId are unavailable or no longer exist.',
            ),
            duration: const Duration(seconds: 4),
          ),
        );
      }
      setState(() {
        _selectedIndex = 2;
      });
    }
  }

  Future<void> _openLiveEmergencyCase(
    ParentEmergencyCaseRecord caseRecord,
  ) async {
    final selected = _selectedStudent;
    if (selected == null || caseRecord.studentUid != selected.studentUid) {
      return;
    }
    final liveRecord = StudentEmergencyRecord(
      id: caseRecord.eventId,
      userId: caseRecord.studentUid,
      tripId: caseRecord.tripId,
      rawEmergencyType: caseRecord.rawEmergencyType,
      emergencyType: caseRecord.emergencyType,
      triggeredAt: caseRecord.triggeredAt,
      rawStatus: caseRecord.rawStatus,
      location: caseRecord.location,
    );
    await _pushPage<void>(
      (_) => EmergencyDetailsScreen.live(
        liveRecord: liveRecord,
        studentName: selected.fullName,
        school: selected.campus,
        liveIsFromCache:
            _isOffline || (_emergencyCasesSnapshot?.isFromCache ?? false),
        liveCaseRecord: caseRecord,
        liveCasesListenable: _emergencyCasesNotifier,
        lifecycleService: _emergencyLifecycleService,
        quickResponseService: _quickResponseService,
        onPermissionDeniedRevocation: _handlePermissionDeniedRevocation,
      ),
    );
  }

  LinkedStudentProfile? get _selectedStudent {
    final active = _activeLinkedStudents;
    if (active.isEmpty) return null;
    for (final s in active) {
      if (s.studentUid == _selectedStudentUid) return s;
    }
    return active.first;
  }

  bool get _isOffline {
    if (_selectedStudent == null) return false;
    final linksCached = _linksSnapshot.isFromCache;
    final studentsCached = _studentsSnapshot.isFromCache;
    final tripsCached =
        (_tripsSnapshot?.isLoaded ?? false) && (_tripsSnapshot?.isFromCache ?? false);
    final emergenciesCached =
        (_emergenciesSnapshot?.isLoaded ?? false) &&
        (_emergenciesSnapshot?.isFromCache ?? false);
    final casesCached =
        (_emergencyCasesSnapshot?.isLoaded ?? false) &&
        (_emergencyCasesSnapshot?.isFromCache ?? false);
    return linksCached || studentsCached || tripsCached || emergenciesCached || casesCached;
  }

  DateTime get _now => _linkingService.now();

  List<ParentAccountLinkRecord> get _pendingLinks =>
      _linksSnapshot.pendingLinksAt(_now);

  List<ParentAccountLinkRecord> get _inactiveLinks =>
      _linksSnapshot.inactiveLinksAt(_now);

  Future<void> _refreshLinkingStateFromServer() async {
    final results = await Future.wait([
      _linkingService.refreshLinksFromServer(),
      _linkingService.refreshLinkedStudentsFromServer(),
    ]);
    if (!mounted) return;
    final links = results[0] as ParentLinksSnapshot?;
    final students = results[1] as LinkedStudentsSnapshot?;
    setState(() {
      if (links != null) _linksSnapshot = links;
      if (students != null) _studentsSnapshot = students;
      _reconcileSelectedStudent();
    });
  }

  Future<void> _loadParentProfile() async {
    final result = await _profileService.loadProfile();
    if (!mounted) return;
    setState(() {
      if (result.isServerConfirmed && result.profile != null) {
        _confirmedProfile = result.profile;
        _cachedFallbackProfile = null;
        _lastProfileLoadError = null;
      } else if (result.isOfflineFallback && result.profile != null) {
        _confirmedProfile = null;
        _cachedFallbackProfile = result.profile;
        _lastProfileLoadError = result.errorMessage;
      } else {
        _confirmedProfile = null;
        _cachedFallbackProfile = null;
        _lastProfileLoadError = result.errorMessage;
      }
    });
  }

  Future<ParentProfileSaveResult> _saveParentProfile({
    required String fullName,
    String? relationship,
    bool clearRelationship = false,
  }) async {
    final result = await _profileService.saveProfile(
      fullName: fullName,
      relationship: relationship,
      clearRelationship: clearRelationship,
      existingCreatedAt: _confirmedProfile?.createdAt,
    );
    if (result.isSuccess && result.profile != null && mounted) {
      setState(() {
        _confirmedProfile = result.profile;
        _cachedFallbackProfile = null;
        _lastProfileLoadError = null;
      });
    }
    return result;
  }

  Future<ParentUnlinkResult> _handleUnlinkStudent(
    LinkedStudentProfile student,
    String pairId,
  ) async {
    final result = await _linkingService.unlinkParent(pairId: pairId);
    if (!mounted) return result;
    if (result.wasTimeout || result.isSuccess) {
      await _refreshLinkingStateFromServer();
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final activeStudents = _activeLinkedStudents;
    final selectedStudent = _selectedStudent;
    final selectedName = selectedStudent?.fullName ?? '';
    final hasLoadedCases =
        selectedStudent != null &&
        (_emergencyCasesSnapshot?.isLoaded ?? false) &&
        _emergencyCasesSnapshot?.studentUid == selectedStudent.studentUid;
    final hasLoadedEvents =
        selectedStudent != null &&
        (_emergenciesSnapshot?.isLoaded ?? false) &&
        _emergenciesSnapshot?.studentUid == selectedStudent.studentUid;
    final int liveEmergencyCount;
    if (hasLoadedCases) {
      final cases = _emergencyCasesSnapshot!.items;
      final unresolvedCount = cases.where(_isUnresolvedKnownCase).length;
      final unknownCount = cases
          .where((c) => c.status == ParentEmergencyCaseStatus.unknown)
          .length;
      final unmatchedLegacyCount = hasLoadedEvents
          ? _emergenciesSnapshot!.items
                .where((e) => !_isEventMatchedByAnyCase(e, cases))
                .length
          : 0;
      if (unresolvedCount > 0 || unmatchedLegacyCount > 0) {
        liveEmergencyCount = unresolvedCount + unmatchedLegacyCount;
      } else {
        liveEmergencyCount = unknownCount;
      }
    } else if (_emergencyCasesSnapshot == null && hasLoadedEvents) {
      liveEmergencyCount = _emergenciesSnapshot!.items.length;
    } else {
      liveEmergencyCount = 0;
    }

    final tabs = [
      _HomeDashboardScreen(
        parentDisplayName: _confirmedProfile?.fullName ?? 'Parent',
        linkedStudents: activeStudents,
        selectedStudent: selectedStudent,
        pendingLinks: _pendingLinks,
        inactiveLinks: _inactiveLinks,
        tripsSnapshot: selectedStudent != null ? _tripsSnapshot : null,
        emergenciesSnapshot: selectedStudent != null
            ? _emergenciesSnapshot
            : null,
        emergencyCasesSnapshot: selectedStudent != null
            ? _emergencyCasesSnapshot
            : null,
        now: _now,
        isOffline: _isOffline,
        streamError: _streamError,
        onSelectStudent: _selectStudent,
        onOpenSettings: _openSettings,
        onLinkStudent: _linkStudent,
        onOpenPendingLink: _openPendingLink,
        onOpenLiveEmergency: _openLiveEmergency,
        onOpenLiveEmergencyCase: _openLiveEmergencyCase,
      ),
      UpdatesScreen(
        updates: const <ParentUpdate>[],
        studentName: selectedName,
        trips: const <TripRecord>[],
        onOpenUpdate: (_) {},
        liveTripsSnapshot: selectedStudent != null
            ? _tripsSnapshot
            : StudentDataSnapshot<StudentTripRecord>.loaded(
                studentUid: '',
                items: const [],
                isFromCache: false,
              ),
        liveEmergenciesSnapshot: selectedStudent != null
            ? _emergenciesSnapshot
            : StudentDataSnapshot<StudentEmergencyRecord>.loaded(
                studentUid: '',
                items: const [],
                isFromCache: false,
              ),
        selectedStudentUid: selectedStudent?.studentUid,
        isStudentLinked: selectedStudent != null,
        isOffline: _isOffline,
      ),
      EmergencyScreen(
        emergencies: const <EmergencyRecord>[],
        studentName: selectedName,
        onOpenEmergency: (_) {},
        liveEmergenciesSnapshot: selectedStudent != null
            ? _emergenciesSnapshot
            : StudentDataSnapshot<StudentEmergencyRecord>.loaded(
                studentUid: '',
                items: const [],
                isFromCache: false,
              ),
        onOpenLiveEmergency: _openLiveEmergency,
        liveEmergencyCasesSnapshot: selectedStudent != null
            ? _emergencyCasesSnapshot
            : StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
                studentUid: '',
                items: const [],
                isFromCache: false,
              ),
        onOpenLiveEmergencyCase: _openLiveEmergencyCase,
        isStudentLinked: selectedStudent != null,
        isOffline: _isOffline,
      ),
      HistoryScreen(
        trips: const <TripRecord>[],
        emergencies: const <EmergencyRecord>[],
        studentName: selectedName,
        onOpenEmergency: (_) {},
        liveTripsSnapshot: selectedStudent != null
            ? _tripsSnapshot
            : StudentDataSnapshot<StudentTripRecord>.loaded(
                studentUid: '',
                items: const [],
                isFromCache: false,
              ),
        liveEmergenciesSnapshot: selectedStudent != null
            ? _emergenciesSnapshot
            : StudentDataSnapshot<StudentEmergencyRecord>.loaded(
                studentUid: '',
                items: const [],
                isFromCache: false,
              ),
        onOpenLiveEmergency: _openLiveEmergency,
        liveEmergencyCasesSnapshot: selectedStudent != null
            ? _emergencyCasesSnapshot
            : StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
                studentUid: '',
                items: const [],
                isFromCache: false,
              ),
        onOpenLiveEmergencyCase: _openLiveEmergencyCase,
        isStudentLinked: selectedStudent != null,
        isOffline: _isOffline,
      ),
    ];

    return Scaffold(
      body: IndexedStack(index: _selectedIndex, children: tabs),
      bottomNavigationBar: ParentBottomNavigation(
        selectedIndex: _selectedIndex,
        onDestinationSelected: (index) {
          setState(() => _selectedIndex = index);
        },
        newEmergencyCount: liveEmergencyCount,
      ),
    );
  }

  Future<void> _linkStudent() async {
    if (_isNavigating || !mounted) return;

    // Re-check server profile if not yet confirmed (never allow cached-only to bypass).
    if (!ParentProfileService.canProceedToConnectStudent(_confirmedProfile)) {
      await _loadParentProfile();
      if (!mounted) return;
    }

    var activeProfile = _confirmedProfile;

    if (!ParentProfileService.canProceedToConnectStudent(activeProfile)) {
      final savedProfile = await _pushPage<ParentProfileData>(
        (_) => ParentProfileScreen(
          profileService: _profileService,
          initialName: _cachedFallbackProfile?.fullName,
          initialRelationship: _cachedFallbackProfile?.relationship,
          initialNotice: _cachedFallbackProfile != null
              ? _lastProfileLoadError
              : null,
        ),
      );
      if (!mounted ||
          !ParentProfileService.canProceedToConnectStudent(savedProfile)) {
        return;
      }
      setState(() {
        _confirmedProfile = savedProfile;
        _cachedFallbackProfile = null;
        _lastProfileLoadError = null;
      });
      activeProfile = savedProfile;
    }

    await _pushPage<bool>(
      (_) => LinkStudentScreen(
        parentProfile: activeProfile,
        linkingService: _linkingService,
        isOffline: _isOffline,
        onEditProfile: () {
          Navigator.of(context).pop();
          _openSettings();
        },
      ),
    );
    if (mounted) {
      await _refreshLinkingStateFromServer();
    }
  }

  Future<void> _openPendingLink(ParentAccountLinkRecord link) async {
    if (_isNavigating || !mounted) return;
    await _pushPage<bool>(
      (_) => LinkStudentScreen(
        parentProfile: _confirmedProfile,
        linkingService: _linkingService,
        initialPendingLink: link,
        isOffline: _isOffline,
      ),
    );
    if (mounted) {
      await _refreshLinkingStateFromServer();
    }
  }

  Future<void> _openSettings() async {
    await _pushPage<void>(
      (_) => ParentSettingsScreen(
        uid: widget.uid,
        parentProfile: _confirmedProfile,
        onSaveProfile: _saveParentProfile,
        linkedStudents: _activeLinkedStudents,
        activePairIdsByStudentUid: _activePairIdsByStudentUid,
        isOffline: _isOffline,
        tripNotificationsEnabled: _tripNotificationsEnabled,
        arrivalNotificationsEnabled: _arrivalNotificationsEnabled,
        emergencyNotificationsEnabled: _emergencyNotificationsEnabled,
        onTripNotificationsChanged: (enabled) {
          setState(() => _tripNotificationsEnabled = enabled);
        },
        onArrivalNotificationsChanged: (enabled) {
          setState(() => _arrivalNotificationsEnabled = enabled);
        },
        onEmergencyNotificationsChanged: (enabled) {
          setState(() => _emergencyNotificationsEnabled = enabled);
        },
        onUnlinkStudent: _handleUnlinkStudent,
      ),
    );
  }

  Future<T?> _pushPage<T>(WidgetBuilder builder) async {
    if (_isNavigating || !mounted) return null;
    _isNavigating = true;
    try {
      return await Navigator.of(
        context,
      ).push<T>(MaterialPageRoute<T>(builder: builder));
    } finally {
      _isNavigating = false;
    }
  }
}

class _HomeDashboardScreen extends StatelessWidget {
  const _HomeDashboardScreen({
    required this.parentDisplayName,
    required this.linkedStudents,
    required this.selectedStudent,
    required this.pendingLinks,
    required this.inactiveLinks,
    required this.tripsSnapshot,
    required this.emergenciesSnapshot,
    required this.emergencyCasesSnapshot,
    required this.now,
    required this.isOffline,
    required this.streamError,
    required this.onSelectStudent,
    required this.onOpenSettings,
    required this.onLinkStudent,
    required this.onOpenPendingLink,
    required this.onOpenLiveEmergency,
    required this.onOpenLiveEmergencyCase,
  });

  final String parentDisplayName;
  final List<LinkedStudentProfile> linkedStudents;
  final LinkedStudentProfile? selectedStudent;
  final List<ParentAccountLinkRecord> pendingLinks;
  final List<ParentAccountLinkRecord> inactiveLinks;
  final StudentDataSnapshot<StudentTripRecord>? tripsSnapshot;
  final StudentDataSnapshot<StudentEmergencyRecord>? emergenciesSnapshot;
  final StudentDataSnapshot<ParentEmergencyCaseRecord>? emergencyCasesSnapshot;
  final DateTime now;
  final bool isOffline;
  final String? streamError;
  final ValueChanged<String> onSelectStudent;
  final VoidCallback onOpenSettings;
  final VoidCallback onLinkStudent;
  final ValueChanged<ParentAccountLinkRecord> onOpenPendingLink;
  final ValueChanged<StudentEmergencyRecord> onOpenLiveEmergency;
  final ValueChanged<ParentEmergencyCaseRecord> onOpenLiveEmergencyCase;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasLinked = selectedStudent != null;

    return InvertedHeaderScaffold(
      headerHeight: 156,
      header: _HomeHeader(
        onOpenSettings: onOpenSettings,
        studentLinked: hasLinked,
        studentName: selectedStudent?.fullName ?? '',
        parentDisplayName: parentDisplayName,
      ),
      body: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                if (isOffline) ...[
                  SurfaceCard(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.wifi_off_rounded,
                          color: AppColors.warning,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Showing cached data. Internet access is required to link or unlink student accounts.',
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                ],
                if (streamError != null) ...[
                  SurfaceCard(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.error_outline_rounded,
                          color: theme.colorScheme.error,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            streamError!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.error,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                ],
                if (pendingLinks.isNotEmpty) ...[
                  SectionHeader(
                    title: 'Pending Requests',
                    count: pendingLinks.length,
                  ),
                  const SizedBox(height: 8),
                  for (final pending in pendingLinks) ...[
                    _PendingRequestCard(
                      link: pending,
                      now: now,
                      onTap: () => onOpenPendingLink(pending),
                    ),
                    const SizedBox(height: 10),
                  ],
                  const SizedBox(height: 8),
                ],
                if (!hasLinked) ...[
                  StudentStatusCard(
                    isLinked: false,
                    studentName: '',
                    school: '',
                    onLinkStudent: onLinkStudent,
                  ),
                  const SizedBox(height: 16),
                  const _PrivacyNote(),
                ] else ...[
                  if (linkedStudents.length > 1) ...[
                    SectionHeader(
                      title: 'Linked Students',
                      count: linkedStudents.length,
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final student in linkedStudents)
                          ChoiceChip(
                            label: Text(student.fullName),
                            selected:
                                student.studentUid ==
                                selectedStudent!.studentUid,
                            onSelected: (_) =>
                                onSelectStudent(student.studentUid),
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                  ],
                  StudentStatusCard(
                    isLinked: true,
                    studentName: selectedStudent!.fullName,
                    school: selectedStudent!.campus,
                    onLinkStudent: onLinkStudent,
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: isOffline ? null : onLinkStudent,
                      icon: const Icon(Icons.person_add_alt_1_rounded),
                      label: const Text('Link Another Student'),
                    ),
                  ),
                  const SizedBox(height: 18),
                  ..._buildEmergencySection(context, selectedStudent!),
                  const SizedBox(height: 18),
                  ..._buildCurrentTripSection(context, selectedStudent!),
                  const SizedBox(height: 18),
                  ..._buildRecentActivitySection(context, selectedStudent!),
                ],
                if (inactiveLinks.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  const SectionHeader(title: 'Recent Request Status'),
                  const SizedBox(height: 8),
                  for (final link in inactiveLinks.take(3)) ...[
                    _InactiveRequestCard(link: link, now: now),
                    const SizedBox(height: 8),
                  ],
                ],
              ]),
            ),
          ),
        ],
      ),
    );
  }
  List<Widget> _buildEmergencySection(
    BuildContext context,
    LinkedStudentProfile student,
  ) {
    final casesSnap = emergencyCasesSnapshot;
    final eventsSnap = emergenciesSnapshot;

    final hasMatchingCases =
        casesSnap != null && casesSnap.studentUid == student.studentUid;
    final hasMatchingEvents =
        eventsSnap != null && eventsSnap.studentUid == student.studentUid;

    if ((hasMatchingCases && casesSnap.isLoading) ||
        (!hasMatchingCases && (!hasMatchingEvents || eventsSnap.isLoading))) {
      return const [
        SectionHeader(title: 'Emergency Alert', count: 0),
        SizedBox(height: 8),
        _LoadingStatusCard(message: 'Loading emergency alerts...'),
      ];
    }

    if (hasMatchingCases && casesSnap.isError) {
      return [
        const SectionHeader(title: 'Emergency Alert', count: 0),
        const SizedBox(height: 8),
        _ErrorStatusCard(
          message:
              casesSnap.errorMessage ??
              'Unable to load emergency alerts right now.',
          isPermissionDenied: casesSnap.isPermissionDenied,
        ),
      ];
    }

    if (hasMatchingCases && casesSnap.isLoaded) {
      final cases = casesSnap.items;
      final unresolvedCases = cases.where(_isUnresolvedKnownCase).toList();
      final unknownCases = cases
          .where((c) => c.status == ParentEmergencyCaseStatus.unknown)
          .toList();
      final unmatchedLegacyEvents =
          hasMatchingEvents && eventsSnap.isLoaded
              ? eventsSnap.items
                    .where((e) => !_isEventMatchedByAnyCase(e, cases))
                    .toList()
              : const <StudentEmergencyRecord>[];

      if (unresolvedCases.isNotEmpty) {
        final latestCase = unresolvedCases.first;
        final activeCount =
            unresolvedCases.length + unmatchedLegacyEvents.length;
        return [
          SectionHeader(title: 'Emergency Alert', count: activeCount),
          const SizedBox(height: 8),
          _HomeLiveEmergencyCaseCard(
            caseRecord: latestCase,
            studentName: student.fullName,
            onTap: () => onOpenLiveEmergencyCase(latestCase),
          ),
          if (unknownCases.isNotEmpty) ...[
            const SizedBox(height: 8),
            _HomeUnknownCaseNoticeCard(
              unknownCount: unknownCases.length,
              onTap: () => onOpenLiveEmergencyCase(unknownCases.first),
            ),
          ],
        ];
      }

      if (unmatchedLegacyEvents.isNotEmpty) {
        final latestLegacy = unmatchedLegacyEvents.first;
        return [
          SectionHeader(
            title: 'Emergency Alert',
            count: unmatchedLegacyEvents.length,
          ),
          const SizedBox(height: 8),
          _HomeLiveEmergencyCard(
            record: latestLegacy,
            studentName: student.fullName,
            onTap: () => onOpenLiveEmergency(latestLegacy),
          ),
          if (unknownCases.isNotEmpty) ...[
            const SizedBox(height: 8),
            _HomeUnknownCaseNoticeCard(
              unknownCount: unknownCases.length,
              onTap: () => onOpenLiveEmergencyCase(unknownCases.first),
            ),
          ],
        ];
      }

      if (unknownCases.isNotEmpty) {
        final latestUnknown = unknownCases.first;
        return [
          SectionHeader(title: 'Emergency Alert', count: unknownCases.length),
          const SizedBox(height: 8),
          _HomeLiveEmergencyCaseCard(
            caseRecord: latestUnknown,
            studentName: student.fullName,
            onTap: () => onOpenLiveEmergencyCase(latestUnknown),
          ),
        ];
      }

      if (cases.isEmpty && hasMatchingEvents && eventsSnap.isLoading) {
        return const [
          SectionHeader(title: 'Emergency Alert', count: 0),
          SizedBox(height: 8),
          _LoadingStatusCard(message: 'Loading emergency alerts...'),
        ];
      }

      if (cases.isEmpty && hasMatchingEvents && eventsSnap.isError) {
        return [
          const SectionHeader(title: 'Emergency Alert', count: 0),
          const SizedBox(height: 8),
          _ErrorStatusCard(
            message:
                eventsSnap.errorMessage ??
                'Unable to load emergency alerts right now.',
            isPermissionDenied: eventsSnap.isPermissionDenied,
          ),
        ];
      }

      return [
        const SectionHeader(title: 'Emergency Alert', count: 0),
        const SizedBox(height: 8),
        _EmptyStatusCard(
          icon: Icons.shield_outlined,
          iconColor: AppColors.successText,
          message: 'No active emergency alerts for ${student.fullName}.',
        ),
      ];
    }

    // Fallback when emergencyCasesSnapshot is not provided for this Student.
    if (hasMatchingEvents && eventsSnap.isError) {
      return [
        const SectionHeader(title: 'Emergency Alert', count: 0),
        const SizedBox(height: 8),
        _ErrorStatusCard(
          message:
              eventsSnap.errorMessage ??
              'Unable to load emergency alerts right now.',
          isPermissionDenied: eventsSnap.isPermissionDenied,
        ),
      ];
    }

    if (!hasMatchingEvents || eventsSnap.items.isEmpty) {
      return [
        const SectionHeader(title: 'Emergency Alert', count: 0),
        const SizedBox(height: 8),
        _EmptyStatusCard(
          icon: Icons.shield_outlined,
          iconColor: AppColors.successText,
          message: 'No active emergency alerts for ${student.fullName}.',
        ),
      ];
    }

    final latest = eventsSnap.items.first;
    return [
      SectionHeader(title: 'Emergency Alert', count: eventsSnap.items.length),
      const SizedBox(height: 8),
      _HomeLiveEmergencyCard(
        record: latest,
        studentName: student.fullName,
        onTap: () => onOpenLiveEmergency(latest),
      ),
    ];
  }

  List<Widget> _buildCurrentTripSection(
    BuildContext context,
    LinkedStudentProfile student,
  ) {
    final snap = tripsSnapshot;

    if (snap == null || snap.isLoading) {
      return const [
        SectionHeader(title: 'Current Trip'),
        SizedBox(height: 8),
        _LoadingStatusCard(message: 'Loading current trip...'),
      ];
    }

    if (snap.isError) {
      return [
        const SectionHeader(title: 'Current Trip'),
        const SizedBox(height: 8),
        _ErrorStatusCard(
          message:
              snap.errorMessage ?? 'Unable to load trip records right now.',
          isPermissionDenied: snap.isPermissionDenied,
        ),
      ];
    }

    final ongoingTrips = snap.items.where((t) => t.status.isOngoing).toList();

    if (ongoingTrips.isEmpty) {
      return [
        const SectionHeader(title: 'Current Trip'),
        const SizedBox(height: 8),
        _EmptyStatusCard(
          icon: Icons.directions_walk_rounded,
          iconColor: AppColors.info,
          message: 'No active trip in progress for ${student.fullName}.',
        ),
      ];
    }

    final activeTrip = ongoingTrips.first;
    return [
      const SectionHeader(title: 'Current Trip'),
      const SizedBox(height: 8),
      _HomeLiveTripCard(trip: activeTrip),
    ];
  }

  List<Widget> _buildRecentActivitySection(
    BuildContext context,
    LinkedStudentProfile student,
  ) {
    final tSnap = tripsSnapshot;
    final eSnap = emergenciesSnapshot;
    final isLoading =
        (tSnap == null || tSnap.isLoading) &&
        (eSnap == null || eSnap.isLoading);

    if (isLoading) {
      return const [
        SectionHeader(title: 'Recent Activity'),
        SizedBox(height: 8),
        _LoadingStatusCard(message: 'Loading recent activity...'),
      ];
    }

    final hasErrorOnly =
        (tSnap?.isError ?? false) && (eSnap?.isError ?? false);
    if (hasErrorOnly) {
      return [
        const SectionHeader(title: 'Recent Activity'),
        const SizedBox(height: 8),
        _ErrorStatusCard(
          message:
              tSnap?.errorMessage ??
              eSnap?.errorMessage ??
              'Unable to load recent activity right now.',
          isPermissionDenied:
              (tSnap?.isPermissionDenied ?? false) ||
              (eSnap?.isPermissionDenied ?? false),
        ),
      ];
    }

    final derived = buildDerivedParentUpdates(
      trips: tSnap != null && tSnap.isLoaded ? tSnap.items : const [],
      emergencies: eSnap != null && eSnap.isLoaded ? eSnap.items : const [],
      studentDisplayName: student.fullName,
    ).take(5).toList();

    if (derived.isEmpty) {
      return [
        const SectionHeader(title: 'Recent Activity'),
        const SizedBox(height: 8),
        _EmptyStatusCard(
          icon: Icons.history_rounded,
          iconColor: AppColors.body,
          message:
              'Trip and emergency updates for ${student.fullName} will appear here once synced.',
        ),
      ];
    }

    return [
      SectionHeader(title: 'Recent Activity', count: derived.length),
      const SizedBox(height: 8),
      for (final update in derived) ...[
        _HomeDerivedActivityCard(update: update),
        const SizedBox(height: 8),
      ],
    ];
  }
}

bool _eventMatchesCase(
  StudentEmergencyRecord event,
  ParentEmergencyCaseRecord caseRecord,
) {
  if (caseRecord.studentUid != event.userId) return false;
  if (caseRecord.eventId == event.id || caseRecord.caseId == event.id) {
    return true;
  }
  final eventCaseId = event.caseId;
  if (eventCaseId != null && eventCaseId == caseRecord.caseId) {
    return true;
  }
  final lastEventId = caseRecord.lastEventId;
  if (lastEventId != null && lastEventId == event.id) {
    return true;
  }
  return false;
}

bool _isEventMatchedByAnyCase(
  StudentEmergencyRecord event,
  List<ParentEmergencyCaseRecord> cases,
) {
  for (final c in cases) {
    if (_eventMatchesCase(event, c)) return true;
  }
  return false;
}

bool _isUnresolvedKnownCase(ParentEmergencyCaseRecord caseRecord) {
  return caseRecord.status == ParentEmergencyCaseStatus.newCase ||
      caseRecord.status == ParentEmergencyCaseStatus.seen ||
      caseRecord.status == ParentEmergencyCaseStatus.acknowledged;
}

class _HomeLiveEmergencyCaseCard extends StatelessWidget {
  const _HomeLiveEmergencyCaseCard({
    required this.caseRecord,
    required this.studentName,
    required this.onTap,
  });

  final ParentEmergencyCaseRecord caseRecord;
  final String studentName;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isUnknown = caseRecord.status == ParentEmergencyCaseStatus.unknown;
    final Color accentColor;
    final Color pillBackground;
    final String pillLabel;
    switch (caseRecord.status) {
      case ParentEmergencyCaseStatus.newCase:
        accentColor = AppColors.primary;
        pillBackground = AppColors.primaryContainer;
        pillLabel = 'NEW';
      case ParentEmergencyCaseStatus.seen:
        accentColor = AppColors.info;
        pillBackground = AppColors.infoBackground;
        pillLabel = 'SEEN';
      case ParentEmergencyCaseStatus.acknowledged:
        accentColor = AppColors.warning;
        pillBackground = AppColors.warningBackground;
        pillLabel = 'ACKNOWLEDGED';
      case ParentEmergencyCaseStatus.resolved:
        accentColor = AppColors.successText;
        pillBackground = AppColors.successBackground;
        pillLabel = 'RESOLVED';
      case ParentEmergencyCaseStatus.unknown:
        accentColor = AppColors.warning;
        pillBackground = AppColors.warningBackground;
        pillLabel = 'UNKNOWN';
    }

    return SurfaceCard(
      onTap: onTap,
      borderColor: accentColor,
      borderWidth: 1.5,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isUnknown
                    ? Icons.help_outline_rounded
                    : Icons.warning_amber_rounded,
                color: accentColor,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  caseRecord.displayTypeLabel,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              StatusPill(
                label: pillLabel,
                color: accentColor,
                backgroundColor: pillBackground,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            studentName,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            formatDateTime(context, caseRecord.triggeredAt),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            isUnknown
                ? 'Unrecognized emergency status (${caseRecord.rawStatus}). Open to review.'
                : caseRecord.locationDisplayText,
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton.tonal(
              onPressed: onTap,
              child: const Text('View Emergency Details'),
            ),
          ),
        ],
      ),
    );
  }
}

class _HomeUnknownCaseNoticeCard extends StatelessWidget {
  const _HomeUnknownCaseNoticeCard({
    required this.unknownCount,
    required this.onTap,
  });

  final int unknownCount;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = unknownCount == 1
        ? '1 emergency case has an unrecognized status. Open to review.'
        : '$unknownCount emergency cases have unrecognized statuses. Open to review.';
    return SurfaceCard(
      onTap: onTap,
      borderColor: AppColors.warning,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.help_outline_rounded, color: AppColors.warning),
          const SizedBox(width: 10),
          Expanded(child: Text(label, style: theme.textTheme.bodySmall)),
        ],
      ),
    );
  }
}

class _HomeLiveEmergencyCard extends StatelessWidget {
  const _HomeLiveEmergencyCard({
    required this.record,
    required this.studentName,
    required this.onTap,
  });

  final StudentEmergencyRecord record;
  final String studentName;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SurfaceCard(
      onTap: onTap,
      borderColor: AppColors.primary,
      borderWidth: 1.5,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.warning_amber_rounded, color: AppColors.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  record.displayTypeLabel,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              StatusPill(
                label: record.rawStatus.toUpperCase(),
                color: AppColors.primary,
                backgroundColor: AppColors.primaryContainer,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            studentName,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            formatDateTime(context, record.triggeredAt),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            record.locationDisplayText,
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton.tonal(
              onPressed: onTap,
              child: const Text('View Emergency Details'),
            ),
          ),
        ],
      ),
    );
  }
}

class _HomeLiveTripCard extends StatelessWidget {
  const _HomeLiveTripCard({required this.trip});

  final StudentTripRecord trip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final statusColor = switch (trip.status) {
      StudentTripStatus.arrived => AppColors.successText,
      StudentTripStatus.helpRequested => AppColors.primary,
      StudentTripStatus.timeoutWarning ||
      StudentTripStatus.expired => AppColors.warning,
      StudentTripStatus.active ||
      StudentTripStatus.extended => AppColors.info,
      StudentTripStatus.cancelled ||
      StudentTripStatus.unknown => theme.colorScheme.onSurfaceVariant,
    };

    return SurfaceCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.route_rounded, color: statusColor),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  trip.status.displayLabel,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: statusColor,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const Divider(height: 20),
          InfoRow(label: 'Destination', value: trip.destination),
          InfoRow(
            label: 'Started',
            value: formatDateTime(context, trip.startedAt),
          ),
          if (trip.derivedExpectedArrivalAt != null)
            InfoRow(
              label: trip.isExpectedArrivalDerived
                  ? 'Estimated arrival (calculated)'
                  : 'Estimated arrival',
              value: formatDateTime(context, trip.derivedExpectedArrivalAt!),
            ),
          if (trip.completedAt != null)
            InfoRow(
              label: 'Completed',
              value: formatDateTime(context, trip.completedAt!),
            ),
          InfoRow(
            label: 'Start location',
            value: trip.startLocationDisplayText,
          ),
        ],
      ),
    );
  }
}

class _HomeDerivedActivityCard extends StatelessWidget {
  const _HomeDerivedActivityCard({required this.update});

  final ParentDerivedUpdate update;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = update.isEmergency
        ? AppColors.primary
        : update.kind == ParentDerivedUpdateKind.tripArrived
        ? AppColors.successText
        : AppColors.info;

    return SurfaceCard(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            update.isEmergency
                ? Icons.warning_amber_rounded
                : update.kind == ParentDerivedUpdateKind.tripArrived
                ? Icons.check_circle_outline_rounded
                : Icons.directions_walk_rounded,
            color: accent,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  update.title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(update.description, style: theme.textTheme.bodySmall),
                const SizedBox(height: 4),
                Text(
                  formatDateTime(context, update.occurredAt),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _LoadingStatusCard extends StatelessWidget {
  const _LoadingStatusCard({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return SurfaceCard(
      child: Row(
        children: [
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(message)),
        ],
      ),
    );
  }
}

class _ErrorStatusCard extends StatelessWidget {
  const _ErrorStatusCard({
    required this.message,
    this.isPermissionDenied = false,
  });

  final String message;
  final bool isPermissionDenied;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SurfaceCard(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            isPermissionDenied
                ? Icons.lock_outline_rounded
                : Icons.error_outline_rounded,
            color: theme.colorScheme.error,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PendingRequestCard extends StatelessWidget {
  const _PendingRequestCard({
    required this.link,
    required this.now,
    required this.onTap,
  });

  final ParentAccountLinkRecord link;
  final DateTime now;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final remaining = link.expiresAt?.difference(now);
    final subtitle = remaining != null && !remaining.isNegative
        ? 'Waiting for Student approval · ${remaining.inMinutes}m ${(remaining.inSeconds % 60).toString().padLeft(2, '0')}s left'
        : 'Waiting for Student approval';

    // Privacy: never expose Student name while pending.
    return SurfaceCard(
      onTap: onTap,
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const CircleAvatar(child: Icon(Icons.hourglass_top_rounded)),
        title: const Text('Student Connection Request'),
        subtitle: Text(subtitle),
        trailing: const StatusPill(
          label: 'PENDING',
          color: AppColors.warning,
          backgroundColor: AppColors.warningBackground,
        ),
      ),
    );
  }
}

class _InactiveRequestCard extends StatelessWidget {
  const _InactiveRequestCard({required this.link, required this.now});

  final ParentAccountLinkRecord link;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final displayStatus = link.displayStatusAt(now);
    final (String title, String badge, Color color, Color bg) =
        switch (displayStatus) {
          ParentLinkStatus.rejected => (
            'Connection request declined by student',
            'REJECTED',
            AppColors.primary,
            const Color(0xFFFEF2F2),
          ),
          ParentLinkStatus.expired => (
            'Connection request expired',
            'EXPIRED',
            AppColors.warning,
            AppColors.warningBackground,
          ),
          ParentLinkStatus.unlinked => (
            'Previous connection unlinked',
            'UNLINKED',
            AppColors.body,
            AppColors.canvas,
          ),
          _ => (
            'Connection request closed',
            'CLOSED',
            AppColors.body,
            AppColors.canvas,
          ),
        };

    return SurfaceCard(
      child: Row(
        children: [
          Expanded(child: Text(title)),
          const SizedBox(width: 8),
          StatusPill(label: badge, color: color, backgroundColor: bg),
        ],
      ),
    );
  }
}

class _HomeHeader extends StatelessWidget {
  const _HomeHeader({
    required this.onOpenSettings,
    required this.studentLinked,
    required this.studentName,
    required this.parentDisplayName,
  });

  final VoidCallback onOpenSettings;
  final bool studentLinked;
  final String studentName;
  final String parentDisplayName;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final displayName = parentDisplayName.trim().isNotEmpty
        ? parentDisplayName.trim()
        : 'Parent';

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${_greeting()},',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: AppColors.white.withValues(alpha: 0.82),
                    fontWeight: FontWeight.w500,
                    fontSize: 13.5,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  displayName,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.headlineMedium?.copyWith(
                    color: AppColors.white,
                    fontWeight: FontWeight.w800,
                    fontSize: 24,
                    height: 1.2,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          IconButton.filledTonal(
            onPressed: onOpenSettings,
            style: IconButton.styleFrom(
              backgroundColor: AppColors.white.withValues(alpha: 0.12),
              foregroundColor: AppColors.white,
              minimumSize: const Size(44, 44),
            ),
            icon: const Icon(Icons.person_outline_rounded, size: 20),
            tooltip: 'Profile & Settings',
          ),
        ],
      ),
    );
  }

  String _greeting() {
    final hour = DateTime.now().hour;
    if (hour < 12) return 'Good morning';
    if (hour < 17) return 'Good afternoon';
    return 'Good evening';
  }
}

class _EmptyStatusCard extends StatelessWidget {
  const _EmptyStatusCard({
    required this.icon,
    required this.iconColor,
    required this.message,
  });

  final IconData icon;
  final Color iconColor;
  final String message;

  @override
  Widget build(BuildContext context) {
    return SurfaceCard(
      child: Row(
        children: [
          Icon(icon, color: iconColor),
          const SizedBox(width: 12),
          Expanded(child: Text(message)),
        ],
      ),
    );
  }
}

class _PrivacyNote extends StatelessWidget {
  const _PrivacyNote();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SurfaceCard(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.verified_user_outlined, color: theme.colorScheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Privacy by design',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Student profile details and safety updates are only shared after your student approves the connection.',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
