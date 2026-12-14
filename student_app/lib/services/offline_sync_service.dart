import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:math';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import 'firebase_service.dart';
import 'local_storage_service.dart';
import 'student_emergency_lock_service.dart';

enum OfflineQueueActionType { tripUpsert, tripArrived, emergencyEvent }

enum OfflineQueueSyncStatus { pending, syncing, permanentlyRejected }

class QueueEventItem {
  final String queueEventId;
  final OfflineQueueActionType actionType;
  final String tripId;
  final String studentUid;
  final int clientReportedArrivalAtMs;
  final int startedAtMs;
  final String destination;
  final int estimatedTravelMinutes;
  final String status;
  final int createdAtMs;
  final int attemptCount;
  final int nextAttemptAtMs;
  final OfflineQueueSyncStatus syncStatus;
  final String? lastErrorCode;
  final String? emergencyEventId;
  final String? emergencyType;
  final int? triggeredAtMs;
  final double? latitude;
  final double? longitude;

  QueueEventItem({
    required this.queueEventId,
    required this.actionType,
    required this.tripId,
    required this.studentUid,
    required this.clientReportedArrivalAtMs,
    required this.startedAtMs,
    required this.destination,
    required this.estimatedTravelMinutes,
    required this.status,
    required this.createdAtMs,
    this.attemptCount = 0,
    this.nextAttemptAtMs = 0,
    this.syncStatus = OfflineQueueSyncStatus.pending,
    this.lastErrorCode,
    this.emergencyEventId,
    this.emergencyType,
    this.triggeredAtMs,
    this.latitude,
    this.longitude,
  });

  Map<String, dynamic> toJson() => {
    'queueEventId': queueEventId,
    'actionType': actionType.name,
    'tripId': tripId,
    'studentUid': studentUid,
    'clientReportedArrivalAtMs': clientReportedArrivalAtMs,
    'startedAtMs': startedAtMs,
    'destination': destination,
    'estimatedTravelMinutes': estimatedTravelMinutes,
    'status': status,
    'createdAtMs': createdAtMs,
    'attemptCount': attemptCount,
    'nextAttemptAtMs': nextAttemptAtMs,
    'syncStatus': syncStatus.name,
    if (lastErrorCode != null) 'lastErrorCode': lastErrorCode,
    if (emergencyEventId != null) 'emergencyEventId': emergencyEventId,
    if (emergencyType != null) 'emergencyType': emergencyType,
    if (triggeredAtMs != null) 'triggeredAtMs': triggeredAtMs,
    if (latitude != null) 'latitude': latitude,
    if (longitude != null) 'longitude': longitude,
  };

  factory QueueEventItem.fromJson(Map<String, dynamic> json) => QueueEventItem(
    queueEventId: json['queueEventId'] as String,
    actionType:
        json['actionType'] == 'emergency_event' ||
            json['actionType'] == 'emergencyEvent'
        ? OfflineQueueActionType.emergencyEvent
        : (json['actionType'] == 'trip_upsert' ||
                  json['actionType'] == 'tripUpsert'
              ? OfflineQueueActionType.tripUpsert
              : OfflineQueueActionType.tripArrived),
    tripId: json['tripId'] as String? ?? '',
    studentUid: json['studentUid'] as String? ?? '',
    clientReportedArrivalAtMs:
        json['clientReportedArrivalAtMs'] as int? ??
        json['createdAtMs'] as int? ??
        DateTime.now().millisecondsSinceEpoch,
    startedAtMs: json['startedAtMs'] as int? ?? 0,
    destination: json['destination'] as String? ?? '',
    estimatedTravelMinutes: json['estimatedTravelMinutes'] as int? ?? 1,
    status: json['status'] as String? ?? 'active',
    createdAtMs:
        json['createdAtMs'] as int? ?? DateTime.now().millisecondsSinceEpoch,
    attemptCount: json['attemptCount'] as int? ?? 0,
    nextAttemptAtMs: json['nextAttemptAtMs'] as int? ?? 0,
    syncStatus: json['syncStatus'] == 'syncing'
        ? OfflineQueueSyncStatus.syncing
        : json['syncStatus'] == 'permanentlyRejected'
        ? OfflineQueueSyncStatus.permanentlyRejected
        : OfflineQueueSyncStatus.pending,
    lastErrorCode: json['lastErrorCode'] as String?,
    emergencyEventId: json['emergencyEventId'] as String?,
    emergencyType: json['emergencyType'] as String?,
    triggeredAtMs: json['triggeredAtMs'] as int?,
    latitude: (json['latitude'] as num?)?.toDouble(),
    longitude: (json['longitude'] as num?)?.toDouble(),
  );

  QueueEventItem copyWith({
    int? attemptCount,
    int? nextAttemptAtMs,
    OfflineQueueSyncStatus? syncStatus,
    String? lastErrorCode,
  }) {
    return QueueEventItem(
      queueEventId: queueEventId,
      actionType: actionType,
      tripId: tripId,
      studentUid: studentUid,
      clientReportedArrivalAtMs: clientReportedArrivalAtMs,
      startedAtMs: startedAtMs,
      destination: destination,
      estimatedTravelMinutes: estimatedTravelMinutes,
      status: status,
      createdAtMs: createdAtMs,
      attemptCount: attemptCount ?? this.attemptCount,
      nextAttemptAtMs: nextAttemptAtMs ?? this.nextAttemptAtMs,
      syncStatus: syncStatus ?? this.syncStatus,
      lastErrorCode: lastErrorCode ?? this.lastErrorCode,
      emergencyEventId: emergencyEventId,
      emergencyType: emergencyType,
      triggeredAtMs: triggeredAtMs,
      latitude: latitude,
      longitude: longitude,
    );
  }
}

class OfflineSyncService {
  Directory? _queueDir;
  Directory? _rejectedDir;
  Directory? _emergencyQueueDir;
  Directory? _rejectedEmergencyDir;
  Directory? _quarantineEmergencyDir;
  static final Set<String> _sharedInFlightSyncIds = {};
  static final Set<String> _sharedInFlightTripIds = {};
  static final Set<String> _sharedInFlightEmergencyIds = {};
  static Timer? _periodicDrainTimer;
  @visibleForTesting
  static Directory? testBaseDirOverride;
  bool _isInitialized = false;

  @visibleForTesting
  static void resetInFlightLocksForTesting() {
    _sharedInFlightSyncIds.clear();
    _sharedInFlightTripIds.clear();
    _sharedInFlightEmergencyIds.clear();
    _periodicDrainTimer?.cancel();
    _periodicDrainTimer = null;
  }

  bool get _isTestEnvironment {
    try {
      final binding = WidgetsBinding.instance.runtimeType.toString();
      return binding.contains('TestWidgetsFlutterBinding') ||
          binding.contains('AutomatedTestWidgetsFlutterBinding');
    } catch (_) {
      return false;
    }
  }

  /// Starts a lightweight periodic queue drain worker (every 15s) while a trip is active.
  void startPeriodicQueueDrain({FirebaseService? firebaseService}) {
    if (_isTestEnvironment) return;
    _periodicDrainTimer?.cancel();
    _periodicDrainTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      drainQueue(firebaseService: firebaseService);
    });
  }

  /// Stops the periodic queue drain worker.
  void stopPeriodicQueueDrain() {
    _periodicDrainTimer?.cancel();
    _periodicDrainTimer = null;
  }

  // Retry backoff schedule in seconds: 5s, 15s, 30s, 60s, 300s (max 5 minutes)
  static const List<int> _retryBackoffSecs = [5, 15, 30, 60, 300];

  static int getBackoffMs(int attemptCount) {
    if (attemptCount <= 0) return 0;
    final index = min(attemptCount - 1, _retryBackoffSecs.length - 1);
    return _retryBackoffSecs[index] * 1000;
  }

  Future<void> initialize({Directory? customBaseDir}) async {
    if (_isInitialized && customBaseDir == null) return;
    try {
      Directory baseDir;
      if (customBaseDir != null) {
        baseDir = customBaseDir;
      } else if (testBaseDirOverride != null) {
        baseDir = testBaseDirOverride!;
      } else {
        try {
          baseDir = await getApplicationDocumentsDirectory();
        } catch (_) {
          baseDir = Directory.systemTemp;
        }
      }
      _queueDir = Directory('${baseDir.path}/pending_sync_queue')
        ..createSync(recursive: true);
      _rejectedDir = Directory('${baseDir.path}/permanently_rejected_queue')
        ..createSync(recursive: true);
      _emergencyQueueDir = Directory('${baseDir.path}/pending_emergency_queue')
        ..createSync(recursive: true);
      _rejectedEmergencyDir = Directory(
        '${baseDir.path}/permanently_rejected_emergency',
      )..createSync(recursive: true);
      _quarantineEmergencyDir = Directory(
        '${baseDir.path}/quarantined_emergency_events',
      )..createSync(recursive: true);

      // Crash recovery: Reset stale syncing items back to pending
      await _recoverStaleSyncingItems();
      _isInitialized = true;
    } catch (e, st) {
      developer.log(
        'OfflineSyncService initialize failed',
        error: e,
        stackTrace: st,
      );
    }
  }

  Future<void> _recoverStaleSyncingItems() async {
    if (_queueDir != null && await _queueDir!.exists()) {
      final files = _queueDir!.listSync().whereType<File>().where(
        (f) => f.path.endsWith('.json'),
      );
      for (final file in files) {
        try {
          final content = await file.readAsString();
          final json = jsonDecode(content) as Map<String, dynamic>;
          final item = QueueEventItem.fromJson(json);
          if (item.syncStatus == OfflineQueueSyncStatus.syncing) {
            final resetItem = item.copyWith(
              syncStatus: OfflineQueueSyncStatus.pending,
            );
            await _writeQueueFile(file.path, resetItem);
          }
        } catch (e) {
          developer.log('Failed to recover queue file ${file.path}', error: e);
        }
      }
    }

    if (_emergencyQueueDir != null && await _emergencyQueueDir!.exists()) {
      final files = _emergencyQueueDir!.listSync().whereType<File>().where(
        (f) => f.path.endsWith('.json'),
      );
      for (final file in files) {
        try {
          final content = await file.readAsString();
          final json = jsonDecode(content) as Map<String, dynamic>;
          final item = QueueEventItem.fromJson(json);
          if (item.syncStatus == OfflineQueueSyncStatus.syncing) {
            final resetItem = item.copyWith(
              syncStatus: OfflineQueueSyncStatus.pending,
            );
            await _writeQueueFile(file.path, resetItem);
          }
        } catch (e) {
          developer.log(
            'Failed to recover emergency queue file ${file.path}',
            error: e,
          );
        }
      }
    }
  }

  Future<void> _writeQueueFile(String path, QueueEventItem item) async {
    final file = File(path);
    await file.writeAsString(jsonEncode(item.toJson()), flush: true);
  }

  Future<int> purgePendingTripUpserts(String tripId) async {
    await initialize();
    if (tripId.trim().isEmpty ||
        _queueDir == null ||
        !await _queueDir!.exists()) {
      return 0;
    }
    int purgedCount = 0;
    try {
      final files = _queueDir!
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.json'))
          .toList();
      for (final file in files) {
        try {
          if (!await file.exists()) continue;
          final content = await file.readAsString();
          final json = jsonDecode(content) as Map<String, dynamic>;
          final itemTripId = (json['tripId'] as String? ?? '').trim();
          final itemStatus = (json['status'] as String? ?? '')
              .trim()
              .toLowerCase();

          if (itemTripId == tripId.trim() && itemStatus == 'active') {
            await file.delete();
            purgedCount++;
            developer.log(
              'OfflineSyncService: Purged pending active queue item ${file.path} for trip $tripId',
            );
          }
        } on FileSystemException catch (e) {
          developer.log(
            'File system error while purging queue file: ${file.path}',
            error: e,
          );
        } catch (e) {
          developer.log(
            'Failed to parse queue file for purge: ${file.path}',
            error: e,
          );
        }
      }
    } catch (e) {
      developer.log(
        'Failed to purge pending trip upserts for $tripId',
        error: e,
      );
    }
    return purgedCount;
  }

  Future<String> enqueueTripUpsert({
    required String tripId,
    required String studentUid,
    required String destination,
    required int estimatedTravelMinutes,
    required int startedAtMs,
  }) async {
    await initialize();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final r = Random.secure()
        .nextInt(0x7FFFFFFF)
        .toRadixString(16)
        .padLeft(8, '0');
    final queueEventId = 'sync_${nowMs}_$r';
    final item = QueueEventItem(
      queueEventId: queueEventId,
      actionType: OfflineQueueActionType.tripUpsert,
      tripId: tripId,
      studentUid: studentUid,
      clientReportedArrivalAtMs: nowMs,
      startedAtMs: startedAtMs,
      destination: destination,
      estimatedTravelMinutes: estimatedTravelMinutes,
      status: 'active',
      createdAtMs: nowMs,
    );
    final filePath = '${_queueDir!.path}/$queueEventId.json';
    await _writeQueueFile(filePath, item);
    return queueEventId;
  }

  Future<String> enqueueCancellation({
    required String tripId,
    required String studentUid,
    required String destination,
    required int estimatedTravelMinutes,
    required int startedAtMs,
  }) async {
    await initialize();
    await purgePendingTripUpserts(tripId);

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final r = Random.secure()
        .nextInt(0x7FFFFFFF)
        .toRadixString(16)
        .padLeft(8, '0');
    final queueEventId = 'sync_cancel_${nowMs}_$r';
    final item = QueueEventItem(
      queueEventId: queueEventId,
      actionType: OfflineQueueActionType.tripUpsert,
      tripId: tripId,
      studentUid: studentUid,
      clientReportedArrivalAtMs: nowMs,
      startedAtMs: startedAtMs,
      destination: destination,
      estimatedTravelMinutes: estimatedTravelMinutes,
      status: 'cancelled',
      createdAtMs: nowMs,
    );
    final filePath = '${_queueDir!.path}/$queueEventId.json';
    await _writeQueueFile(filePath, item);
    return queueEventId;
  }

  Future<String> enqueueArrival({
    required String tripId,
    required String studentUid,
    required int clientReportedArrivalAtMs,
  }) async {
    await initialize();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final r = Random.secure()
        .nextInt(0x7FFFFFFF)
        .toRadixString(16)
        .padLeft(8, '0');
    final queueEventId = 'sync_${nowMs}_$r';
    final item = QueueEventItem(
      queueEventId: queueEventId,
      actionType: OfflineQueueActionType.tripArrived,
      tripId: tripId,
      studentUid: studentUid,
      clientReportedArrivalAtMs: clientReportedArrivalAtMs,
      startedAtMs: 0,
      destination: '',
      estimatedTravelMinutes: 1,
      status: 'arrived',
      createdAtMs: nowMs,
    );
    final filePath = '${_queueDir!.path}/$queueEventId.json';
    await _writeQueueFile(filePath, item);
    return queueEventId;
  }

  Future<String> enqueueEmergencyEvent(
    EmergencyEventRequest request, {
    String? studentUid,
  }) async {
    await initialize();
    final trimmedUid = (studentUid ?? '').trim();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final item = QueueEventItem(
      queueEventId: request.eventId,
      actionType: OfflineQueueActionType.emergencyEvent,
      tripId: request.tripId,
      studentUid: trimmedUid,
      clientReportedArrivalAtMs: nowMs,
      startedAtMs: 0,
      destination: '',
      estimatedTravelMinutes: 1,
      status: 'active',
      createdAtMs: nowMs,
      emergencyEventId: request.eventId,
      emergencyType: request.emergencyType,
      triggeredAtMs: request.triggeredAtMs,
      latitude: request.latitude,
      longitude: request.longitude,
    );
    final filePath = '${_emergencyQueueDir!.path}/${request.eventId}.json';
    await _writeQueueFile(filePath, item);
    return request.eventId;
  }

  Future<List<QueueEventItem>> getPendingEmergencyItems() async {
    await initialize();
    if (_emergencyQueueDir == null || !await _emergencyQueueDir!.exists()) {
      return [];
    }
    final items = <QueueEventItem>[];
    final files = _emergencyQueueDir!.listSync().whereType<File>().where(
      (f) => f.path.endsWith('.json'),
    );
    for (final file in files) {
      try {
        final content = await file.readAsString();
        final json = jsonDecode(content) as Map<String, dynamic>;
        items.add(QueueEventItem.fromJson(json));
      } catch (e) {
        developer.log(
          'Failed to read emergency queue file ${file.path}',
          error: e,
        );
      }
    }
    items.sort((a, b) => a.createdAtMs.compareTo(b.createdAtMs));
    return items;
  }

  Future<void> removeEmergencyQueueItem(String eventId) async {
    await initialize();
    if (_emergencyQueueDir == null || !await _emergencyQueueDir!.exists()) {
      return;
    }
    final filePath = '${_emergencyQueueDir!.path}/$eventId.json';
    final file = File(filePath);
    if (await file.exists()) {
      await file.delete();
    }
  }

  Future<void> drainEmergencyQueue({FirebaseService? firebaseService}) async {
    await initialize();
    final items = await getPendingEmergencyItems();
    if (items.isEmpty) return;

    final fbService = firebaseService ?? FirebaseService();
    final String? currentUid;
    try {
      currentUid = await fbService.ensureAnonymousAuth(
        timeout: const Duration(seconds: 3),
      );
    } catch (e) {
      developer.log(
        'OfflineSyncService: Authentication unavailable during drainEmergencyQueue: $e',
      );
      return;
    }

    if (currentUid == null || currentUid.isEmpty) {
      developer.log(
        'OfflineSyncService: Current UID unavailable; skipping drainEmergencyQueue.',
      );
      return;
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;

    for (final item in items) {
      final eventId = item.emergencyEventId ?? item.queueEventId;
      if (_sharedInFlightEmergencyIds.contains(eventId)) continue;
      if (nowMs < item.nextAttemptAtMs) continue;

      final itemUid = item.studentUid.trim();

      // Quarantine ONLY when currentUid is valid AND (itemUid is empty or mismatched)
      if (itemUid.isEmpty || itemUid != currentUid) {
        developer.log(
          'OfflineSyncService: Quarantining emergency queue item $eventId (itemUid="$itemUid", currentUid="$currentUid").',
        );
        bool quarantineSaved = false;
        try {
          if (_quarantineEmergencyDir != null &&
              await _quarantineEmergencyDir!.exists()) {
            final quarantinePath =
                '${_quarantineEmergencyDir!.path}/$eventId.json';
            final quarantineFile = File(quarantinePath);
            if (!await quarantineFile.exists()) {
              await _writeQueueFile(quarantinePath, item);
            }
            if (await quarantineFile.exists()) {
              quarantineSaved = true;
            }
          }
        } catch (e) {
          developer.log(
            'OfflineSyncService: Quarantine write failed for $eventId: $e',
          );
        }

        if (quarantineSaved) {
          final activePath = '${_emergencyQueueDir!.path}/$eventId.json';
          final activeFile = File(activePath);
          if (await activeFile.exists()) {
            await activeFile.delete();
          }
        }
        continue;
      }

      _sharedInFlightEmergencyIds.add(eventId);
      try {
        final filePath = '${_emergencyQueueDir!.path}/$eventId.json';
        final file = File(filePath);
        if (!await file.exists()) continue;

        final syncingItem = item.copyWith(
          syncStatus: OfflineQueueSyncStatus.syncing,
          attemptCount: item.attemptCount + 1,
        );
        await _writeQueueFile(filePath, syncingItem);

        final request = await fbService.buildEmergencyEventRequest(
          eventId: eventId,
          deviceId: 'local_device',
          tripId: item.tripId,
          latitude: item.latitude,
          longitude: item.longitude,
          emergencyType: item.emergencyType ?? 'SOS',
          triggeredAtMs: item.triggeredAtMs ?? item.createdAtMs,
        );

        final outcome = await fbService.recordEmergencyEvent(request);
        if (outcome.isRecorded) {
          final receipt = outcome.receipt;
          final lockCaseId = receipt?.caseId ?? eventId;
          const storage = LocalStorageService();
          await storage.saveActiveEmergencyCaseId(
            lockCaseId,
            studentUid: currentUid,
          );
          if (receipt?.status == 'resolved') {
            final currentLocks = await storage.readEmergencyTripLockCaseIds(
                  studentUid: currentUid,
                ) ??
                const <String>[];
            final updatedLocks =
                currentLocks
                    .where((id) => id != lockCaseId && id != eventId)
                    .toList();
            await storage.saveEmergencyTripLock(
              locked: updatedLocks.isNotEmpty,
              caseIds: updatedLocks,
              studentUid: currentUid,
            );
          } else {
            await StudentEmergencyLockService(
              storage: storage,
            ).addLocalLockCaseId(lockCaseId, studentUid: currentUid);
          }
          if (await file.exists()) await file.delete();
        } else {
          final errStr = outcome.error?.toString() ?? '';
          if (errStr.contains('permission-denied') ||
              errStr.contains('unauthenticated')) {
            if (_rejectedEmergencyDir != null) {
              final rejectedPath =
                  '${_rejectedEmergencyDir!.path}/$eventId.json';
              final rejectedItem = syncingItem.copyWith(
                syncStatus: OfflineQueueSyncStatus.permanentlyRejected,
                lastErrorCode: errStr,
              );
              await _writeQueueFile(rejectedPath, rejectedItem);
            }
            if (await file.exists()) await file.delete();
          } else {
            final nextAttempt = nowMs + getBackoffMs(syncingItem.attemptCount);
            final retryItem = syncingItem.copyWith(
              syncStatus: OfflineQueueSyncStatus.pending,
              nextAttemptAtMs: nextAttempt,
              lastErrorCode: errStr,
            );
            await _writeQueueFile(filePath, retryItem);
          }
        }
      } catch (e) {
        final filePath = '${_emergencyQueueDir!.path}/$eventId.json';
        final file = File(filePath);
        if (await file.exists()) {
          final nextAttempt = nowMs + getBackoffMs(item.attemptCount + 1);
          final retryItem = item.copyWith(
            syncStatus: OfflineQueueSyncStatus.pending,
            attemptCount: item.attemptCount + 1,
            nextAttemptAtMs: nextAttempt,
            lastErrorCode: e.toString(),
          );
          await _writeQueueFile(filePath, retryItem);
        }
      } finally {
        _sharedInFlightEmergencyIds.remove(eventId);
      }
    }
  }

  Future<List<QueueEventItem>> getPendingQueueItems() async {
    await initialize();
    if (_queueDir == null || !await _queueDir!.exists()) return [];
    final items = <QueueEventItem>[];
    final files = _queueDir!.listSync().whereType<File>().where(
      (f) => f.path.endsWith('.json'),
    );
    for (final file in files) {
      try {
        final content = await file.readAsString();
        final json = jsonDecode(content) as Map<String, dynamic>;
        items.add(QueueEventItem.fromJson(json));
      } catch (e) {
        developer.log('Failed to read queue file ${file.path}', error: e);
      }
    }
    items.sort((a, b) => a.createdAtMs.compareTo(b.createdAtMs));
    return items;
  }

  Future<void> drainQueue({
    FirebaseService? firebaseService,
    FirebaseFunctions? functions,
    bool ignoreNextAttemptAt = false,
  }) async {
    await initialize();
    final items = await getPendingQueueItems();
    if (items.isEmpty) return;

    final nowMs = DateTime.now().millisecondsSinceEpoch;

    // Group items by tripId to enforce sequential dependency: trip_upsert before trip_arrived
    final Map<String, List<QueueEventItem>> itemsByTrip = {};
    for (final item in items) {
      itemsByTrip.putIfAbsent(item.tripId, () => []).add(item);
    }

    for (final tripId in itemsByTrip.keys) {
      if (_sharedInFlightTripIds.contains(tripId)) continue;
      _sharedInFlightTripIds.add(tripId);

      try {
        final tripItems = itemsByTrip[tripId]!;
        for (final item in tripItems) {
          if (_sharedInFlightSyncIds.contains(item.queueEventId)) continue;
          if (!ignoreNextAttemptAt && nowMs < item.nextAttemptAtMs) continue;

          _sharedInFlightSyncIds.add(item.queueEventId);
          try {
            final filePath = '${_queueDir!.path}/${item.queueEventId}.json';
            final file = File(filePath);
            if (!await file.exists()) {
              continue;
            }

            final syncingItem = item.copyWith(
              syncStatus: OfflineQueueSyncStatus.syncing,
              attemptCount: item.attemptCount + 1,
            );
            await _writeQueueFile(filePath, syncingItem);

            if (item.actionType == OfflineQueueActionType.tripUpsert) {
              final hasSubsequentTerminal = tripItems.any(
                (other) =>
                    other.createdAtMs >= item.createdAtMs &&
                    (other.actionType == OfflineQueueActionType.tripArrived ||
                        other.status == 'cancelled'),
              );
              if (item.status == 'active' && hasSubsequentTerminal) {
                developer.log(
                  'OfflineSyncService: Purging obsolete active queue item ${item.queueEventId} superseded by terminal status.',
                );
                await file.delete();
                continue;
              }

              final fbService = firebaseService ?? FirebaseService();
              final result = await fbService.saveOrUpdateTrip(
                tripId: item.tripId,
                destination: item.destination,
                estimatedTravelMinutes: item.estimatedTravelMinutes,
                startedAt: DateTime.fromMillisecondsSinceEpoch(
                  item.startedAtMs,
                ),
                status: item.status,
                enqueueSync: false,
              );

              if (result == FirestoreWriteStatus.acknowledged) {
                await file.delete();
                if (item.status == 'cancelled') {
                  await purgePendingTripUpserts(item.tripId);
                }
              } else {
                final nextAttempt =
                    nowMs + getBackoffMs(syncingItem.attemptCount);
                final retryItem = syncingItem.copyWith(
                  syncStatus: OfflineQueueSyncStatus.pending,
                  nextAttemptAtMs: nextAttempt,
                );
                await _writeQueueFile(filePath, retryItem);

                final hasSubsequentTerminalOrArrival = tripItems.any(
                  (other) =>
                      (other.actionType == OfflineQueueActionType.tripArrived ||
                          other.status == 'cancelled') &&
                      other.createdAtMs >= item.createdAtMs,
                );
                if (!hasSubsequentTerminalOrArrival) {
                  break; // Stop processing for this tripId unless a subsequent terminal item is waiting.
                }
              }
            } else if (item.actionType == OfflineQueueActionType.tripArrived) {
              try {
                String? outcome;
                if (functions != null) {
                  try {
                    final callable = functions.httpsCallable('markTripArrived');
                    final res = await callable.call<Map<String, dynamic>>({
                      'tripId': item.tripId,
                      'clientReportedArrivalAtMs':
                          item.clientReportedArrivalAtMs,
                    });
                    outcome = res.data['outcome'] as String?;
                  } on FirebaseFunctionsException catch (fe) {
                    if (fe.code == 'not-found') {
                      developer.log(
                        'OfflineSyncService: markTripArrived callable not found (Spark plan). Executing direct arrival fallback.',
                      );
                      final fbService = firebaseService ?? FirebaseService();
                      final writeStatus = await fbService.saveOrUpdateTrip(
                        tripId: item.tripId,
                        destination: item.destination,
                        estimatedTravelMinutes: item.estimatedTravelMinutes,
                        startedAt: DateTime.fromMillisecondsSinceEpoch(
                          item.startedAtMs,
                        ),
                        completedAt: DateTime.fromMillisecondsSinceEpoch(
                          item.clientReportedArrivalAtMs,
                        ),
                        status: 'arrived',
                        enqueueSync: false,
                      );
                      if (writeStatus == FirestoreWriteStatus.acknowledged) {
                        outcome = 'arrived';
                      }
                    } else {
                      rethrow;
                    }
                  }
                } else {
                  final fbService = firebaseService ?? FirebaseService();
                  final writeStatus = await fbService.saveOrUpdateTrip(
                    tripId: item.tripId,
                    destination: item.destination,
                    estimatedTravelMinutes: item.estimatedTravelMinutes,
                    startedAt: DateTime.fromMillisecondsSinceEpoch(
                      item.startedAtMs,
                    ),
                    completedAt: DateTime.fromMillisecondsSinceEpoch(
                      item.clientReportedArrivalAtMs,
                    ),
                    status: 'arrived',
                    enqueueSync: false,
                  );
                  if (writeStatus == FirestoreWriteStatus.acknowledged) {
                    outcome = 'arrived';
                  }
                }

                if (outcome == 'arrived' ||
                    outcome == 'already_arrived' ||
                    outcome == 'repaired_legacy_arrival') {
                  await file.delete();

                  // Purge preceding stale tripUpsert entries for this tripId created before or at arrival
                  for (final precedingItem in tripItems) {
                    if (precedingItem.actionType ==
                            OfflineQueueActionType.tripUpsert &&
                        precedingItem.createdAtMs <= item.createdAtMs) {
                      final stalePath =
                          '${_queueDir!.path}/${precedingItem.queueEventId}.json';
                      final staleFile = File(stalePath);
                      if (await staleFile.exists()) {
                        await staleFile.delete();
                      }
                    }
                  }
                } else {
                  final nextAttempt =
                      nowMs + getBackoffMs(syncingItem.attemptCount);
                  final retryItem = syncingItem.copyWith(
                    syncStatus: OfflineQueueSyncStatus.pending,
                    nextAttemptAtMs: nextAttempt,
                  );
                  await _writeQueueFile(filePath, retryItem);
                }
              } on FirebaseFunctionsException catch (fe) {
                if (fe.code == 'permission-denied' ||
                    fe.code == 'invalid-argument') {
                  // Permanent rejection retention
                  final rejectedPath =
                      '${_rejectedDir!.path}/${item.queueEventId}.json';
                  final rejectedItem = syncingItem.copyWith(
                    syncStatus: OfflineQueueSyncStatus.permanentlyRejected,
                    lastErrorCode: fe.code,
                  );
                  await _writeQueueFile(rejectedPath, rejectedItem);
                  if (await file.exists()) await file.delete();
                } else {
                  // Transient error or not-found with pending upsert: schedule retry backoff
                  final nextAttempt =
                      nowMs + getBackoffMs(syncingItem.attemptCount);
                  final retryItem = syncingItem.copyWith(
                    syncStatus: OfflineQueueSyncStatus.pending,
                    nextAttemptAtMs: nextAttempt,
                    lastErrorCode: fe.code,
                  );
                  await _writeQueueFile(filePath, retryItem);
                }
              } catch (e) {
                // Network/Unknown transient error: schedule retry backoff
                final nextAttempt =
                    nowMs + getBackoffMs(syncingItem.attemptCount);
                final retryItem = syncingItem.copyWith(
                  syncStatus: OfflineQueueSyncStatus.pending,
                  nextAttemptAtMs: nextAttempt,
                  lastErrorCode: e.toString(),
                );
                await _writeQueueFile(filePath, retryItem);
              }
            }
          } finally {
            _sharedInFlightSyncIds.remove(item.queueEventId);
          }
        }
      } finally {
        _sharedInFlightTripIds.remove(tripId);
      }
    }
  }
}
