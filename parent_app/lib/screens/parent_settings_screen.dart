import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../services/parent_linking_service.dart';
import '../services/parent_profile_service.dart';
import '../theme/app_theme.dart';
import '../widgets/inverted_header_scaffold.dart';
import '../widgets/ui_helpers.dart';

typedef SaveParentProfileCallback = Future<ParentProfileSaveResult> Function({
  required String fullName,
  String? relationship,
  bool clearRelationship,
});

typedef UnlinkStudentCallback = Future<ParentUnlinkResult> Function(
  LinkedStudentProfile student,
  String pairId,
);

class ParentSettingsScreen extends StatefulWidget {
  const ParentSettingsScreen({
    required this.uid,
    required this.linkedStudents,
    required this.activePairIdsByStudentUid,
    required this.tripNotificationsEnabled,
    required this.arrivalNotificationsEnabled,
    required this.emergencyNotificationsEnabled,
    required this.onTripNotificationsChanged,
    required this.onArrivalNotificationsChanged,
    required this.onEmergencyNotificationsChanged,
    this.onUnlinkStudent,
    this.parentProfile,
    this.onSaveProfile,
    this.isOffline = false,
    super.key,
  });

  final String uid;
  final List<LinkedStudentProfile> linkedStudents;
  final Map<String, String> activePairIdsByStudentUid;
  final bool tripNotificationsEnabled;
  final bool arrivalNotificationsEnabled;
  final bool emergencyNotificationsEnabled;
  final ValueChanged<bool> onTripNotificationsChanged;
  final ValueChanged<bool> onArrivalNotificationsChanged;
  final ValueChanged<bool> onEmergencyNotificationsChanged;
  final UnlinkStudentCallback? onUnlinkStudent;
  final ParentProfileData? parentProfile;
  final SaveParentProfileCallback? onSaveProfile;
  final bool isOffline;

  @override
  State<ParentSettingsScreen> createState() => _ParentSettingsScreenState();
}

class _ParentSettingsScreenState extends State<ParentSettingsScreen> {
  late ParentProfileData? _profile = widget.parentProfile;
  late List<LinkedStudentProfile> _linkedStudents = List.of(
    widget.linkedStudents,
  );
  late Map<String, String> _pairIdsByStudentUid = Map.of(
    widget.activePairIdsByStudentUid,
  );
  String? _unlinkingStudentUid;
  String? _unlinkError;

  @override
  void didUpdateWidget(covariant ParentSettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.parentProfile != oldWidget.parentProfile) {
      _profile = widget.parentProfile;
    }
    if (widget.linkedStudents != oldWidget.linkedStudents) {
      _linkedStudents = List.of(widget.linkedStudents);
    }
    if (widget.activePairIdsByStudentUid !=
        oldWidget.activePairIdsByStudentUid) {
      _pairIdsByStudentUid = Map.of(widget.activePairIdsByStudentUid);
    }
  }

  Future<void> _openEditProfileDialog() async {
    final saveCallback = widget.onSaveProfile;
    if (saveCallback == null) return;

    final savedProfile = await showDialog<ParentProfileData>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => _EditParentProfileDialog(
        initialName: _profile?.fullName ?? '',
        initialRelationship: _profile?.relationship,
        onSave: saveCallback,
      ),
    );

    if (savedProfile != null && mounted) {
      setState(() => _profile = savedProfile);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Profile updated successfully.')),
      );
    }
  }

  Future<void> _confirmUnlink(
    BuildContext context,
    LinkedStudentProfile student,
  ) async {
    if (_unlinkingStudentUid != null) return;
    if (widget.isOffline) {
      setState(() {
        _unlinkError =
            'Internet access is required to unlink a student. Please reconnect and try again.';
      });
      return;
    }

    final pairId = _pairIdsByStudentUid[student.studentUid];
    final unlinkCallback = widget.onUnlinkStudent;
    if (pairId == null || pairId.isEmpty || unlinkCallback == null) {
      setState(() {
        _unlinkError =
            'This connection is no longer active or has already been unlinked.';
      });
      return;
    }

    final shouldUnlink = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: Text('Unlink ${student.fullName}?'),
        content: Text(
          'Are you sure you want to unlink ${student.fullName}? You will stop receiving their trip updates and emergency alerts. Past trip and emergency records will be preserved.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            style: TextButton.styleFrom(foregroundColor: AppColors.body),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Unlink'),
          ),
        ],
      ),
    );

    if (shouldUnlink != true || !mounted) return;

    setState(() {
      _unlinkingStudentUid = student.studentUid;
      _unlinkError = null;
    });

    final result = await unlinkCallback(student, pairId);
    if (!mounted) return;

    setState(() {
      _unlinkingStudentUid = null;
      if (result.isSuccess) {
        _linkedStudents.removeWhere((s) => s.studentUid == student.studentUid);
        _pairIdsByStudentUid.remove(student.studentUid);
        _unlinkError = null;
      } else {
        _unlinkError =
            result.errorMessage ??
            'Could not unlink ${student.fullName} right now. Please try again.';
      }
    });

    if (result.isSuccess && mounted) {
      ScaffoldMessenger.of(this.context).showSnackBar(
        SnackBar(content: Text('${student.fullName} has been unlinked.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final displayName =
        (_profile != null && _profile!.fullName.trim().isNotEmpty)
        ? _profile!.fullName
        : 'Parent';
    final displayInitials = _profile?.initials ?? 'P';
    final displaySubtitle =
        (_profile?.relationship != null && _profile!.relationship!.isNotEmpty)
        ? '${_profile!.relationship} • Anonymous app session'
        : 'Anonymous app session';

    return InvertedHeaderScaffold(
      headerHeight: 88,
      header: PageHeader(
        title: 'Profile & Settings',
        onBack: () => Navigator.of(context).maybePop(),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SurfaceCard(
            child: Row(
              children: [
                CircleAvatar(
                  radius: 26,
                  backgroundColor: theme.colorScheme.primary,
                  child: Text(
                    displayInitials,
                    style: theme.textTheme.titleLarge?.copyWith(
                      color: theme.colorScheme.onPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        displayName,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        displaySubtitle,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.onSaveProfile != null)
                  TextButton.icon(
                    onPressed: _openEditProfileDialog,
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text('Edit'),
                  )
                else
                  const StatusPill(
                    label: 'ACTIVE',
                    color: AppColors.successText,
                    backgroundColor: AppColors.successBackground,
                  ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          const SectionHeader(title: 'Account'),
          SurfaceCard(
            child: Column(
              children: [
                const ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.verified_user_outlined),
                  title: Text('Account status'),
                  subtitle: Text('Automatically authenticated for this app'),
                  trailing: Text('Anonymous'),
                ),
                if (kDebugMode) ...[
                  const Divider(),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.fingerprint_rounded),
                    title: const Text('Development UID'),
                    subtitle: SelectableText(widget.uid),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 20),
          SectionHeader(
            title: _linkedStudents.length > 1
                ? 'Linked Students (${_linkedStudents.length})'
                : 'Linked Student',
          ),
          if (_unlinkError != null) ...[
            const SizedBox(height: 6),
            SurfaceCard(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    color: theme.colorScheme.error,
                    size: 20,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _unlinkError!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (_linkedStudents.isNotEmpty)
            for (var i = 0; i < _linkedStudents.length; i++) ...[
              _buildLinkedStudentCard(context, _linkedStudents[i]),
              if (i < _linkedStudents.length - 1) const SizedBox(height: 10),
            ]
          else
            const SurfaceCard(
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.link_off_rounded),
                title: Text('No student linked'),
                subtitle: Text('Link a student from the Home tab.'),
              ),
            ),
          const SizedBox(height: 20),
          const SectionHeader(title: 'Notifications'),
          SurfaceCard(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              children: [
                SwitchListTile(
                  title: const Text('Trip Started'),
                  subtitle: const Text('Receive trip start updates'),
                  value: widget.tripNotificationsEnabled,
                  onChanged: widget.onTripNotificationsChanged,
                ),
                const Divider(height: 1),
                SwitchListTile(
                  title: const Text('Safe Arrival Confirmed'),
                  subtitle: const Text('When your student arrives'),
                  value: widget.arrivalNotificationsEnabled,
                  onChanged: widget.onArrivalNotificationsChanged,
                ),
                const Divider(height: 1),
                SwitchListTile(
                  title: const Text('Emergency alerts'),
                  subtitle: const Text('Safety-critical notifications'),
                  value: widget.emergencyNotificationsEnabled,
                  onChanged: widget.onEmergencyNotificationsChanged,
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
            child: Text(
              'Notification preferences are local settings. Emergency alerts should always remain enabled.',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(height: 20),
          SurfaceCard(
            onTap: () => showAboutDialog(
              context: context,
              applicationName: 'LisKo Parent',
              applicationVersion: '1.0',
              children: const [
                Text(
                  'A companion app for parents and guardians of PUP Santa Maria students.',
                ),
              ],
            ),
            child: const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.info_outline_rounded),
              title: Text('About LisKo'),
              trailing: Icon(Icons.chevron_right_rounded),
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _buildLinkedStudentCard(
    BuildContext context,
    LinkedStudentProfile student,
  ) {
    final theme = Theme.of(context);
    final isUnlinking = _unlinkingStudentUid == student.studentUid;
    final hasPairId = _pairIdsByStudentUid[student.studentUid] != null;

    return SurfaceCard(
      child: Column(
        children: [
          Row(
            children: [
              CircleAvatar(
                backgroundColor: theme.colorScheme.primaryContainer,
                child: Text(student.initials),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      student.fullName,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(student.campus, style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
              const StatusPill(
                label: 'LINKED',
                color: AppColors.successText,
                backgroundColor: AppColors.successBackground,
              ),
            ],
          ),
          if (widget.onUnlinkStudent != null && hasPairId) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.primary,
                ),
                onPressed: (isUnlinking ||
                        _unlinkingStudentUid != null ||
                        widget.isOffline)
                    ? null
                    : () => _confirmUnlink(context, student),
                icon: isUnlinking
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppColors.primary,
                        ),
                      )
                    : const Icon(Icons.link_off_rounded, size: 18),
                label: Text(
                  isUnlinking ? 'Unlinking...' : 'Unlink ${student.fullName}',
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _EditParentProfileDialog extends StatefulWidget {
  const _EditParentProfileDialog({
    required this.initialName,
    required this.initialRelationship,
    required this.onSave,
  });

  final String initialName;
  final String? initialRelationship;
  final SaveParentProfileCallback onSave;

  @override
  State<_EditParentProfileDialog> createState() =>
      _EditParentProfileDialogState();
}

class _EditParentProfileDialogState extends State<_EditParentProfileDialog> {
  late final TextEditingController _nameController = TextEditingController(
    text: widget.initialName,
  );
  late String? _relationship = widget.initialRelationship;
  bool _isSaving = false;
  String? _errorText;

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_isSaving) return;
    final validationError = ParentProfileService.validateFullName(
      _nameController.text,
    );
    if (validationError != null) {
      setState(() => _errorText = validationError);
      return;
    }

    setState(() {
      _isSaving = true;
      _errorText = null;
    });

    final result = await widget.onSave(
      fullName: _nameController.text,
      relationship: _relationship,
      clearRelationship: _relationship == null,
    );

    if (!mounted) return;
    setState(() => _isSaving = false);

    if (result.isSuccess && result.profile != null) {
      Navigator.of(context).pop<ParentProfileData>(result.profile);
      return;
    }

    setState(() {
      _errorText =
          result.errorMessage ??
          'Could not update your profile right now. Please try again.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('Edit Profile'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _nameController,
              enabled: !_isSaving,
              textCapitalization: TextCapitalization.words,
              maxLength: ParentProfileService.maxFullNameLength,
              decoration: const InputDecoration(
                labelText: 'Full Name',
                hintText: 'Enter your full name',
                counterText: '',
              ),
              onChanged: (_) {
                if (_errorText != null) {
                  setState(() => _errorText = null);
                }
              },
            ),
            const SizedBox(height: 14),
            Text(
              'Relationship (Optional)',
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final rel in ParentProfileService.approvedRelationships)
                  ChoiceChip(
                    label: Text(rel),
                    selected: _relationship == rel,
                    onSelected: _isSaving
                        ? null
                        : (selected) {
                            setState(
                              () => _relationship = selected ? rel : null,
                            );
                          },
                  ),
              ],
            ),
            if (_errorText != null) ...[
              const SizedBox(height: 10),
              Text(
                _errorText!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _isSaving ? null : _submit,
          child: _isSaving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text('Save'),
        ),
      ],
    );
  }
}
