import 'package:flutter/material.dart';

import '../services/parent_profile_service.dart';
import '../widgets/inverted_header_scaffold.dart';
import '../widgets/ui_helpers.dart';

/// Dedicated Full Name entry screen shown to first-time Parents (or when no
/// server-confirmed profile exists yet) before connecting with a Student.
class ParentProfileScreen extends StatefulWidget {
  const ParentProfileScreen({
    required this.profileService,
    this.initialName,
    this.initialRelationship,
    this.initialNotice,
    super.key,
  });

  final ParentProfileService profileService;
  final String? initialName;
  final String? initialRelationship;
  final String? initialNotice;

  @override
  State<ParentProfileScreen> createState() => _ParentProfileScreenState();
}

class _ParentProfileScreenState extends State<ParentProfileScreen> {
  late final TextEditingController _nameController = TextEditingController(
    text: widget.initialName ?? '',
  );
  late String? _selectedRelationship = widget.initialRelationship;
  bool _isSaving = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _errorText = widget.initialNotice;
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  bool get _canSubmit => !_isSaving && _nameController.text.trim().isNotEmpty;

  Future<void> _handleSaveAndContinue() async {
    if (_isSaving) return;

    final rawName = _nameController.text;
    final validationError = ParentProfileService.validateFullName(rawName);
    if (validationError != null) {
      setState(() => _errorText = validationError);
      return;
    }

    setState(() {
      _isSaving = true;
      _errorText = null;
    });

    final result = await widget.profileService.saveProfile(
      fullName: rawName,
      relationship: _selectedRelationship,
      clearRelationship: _selectedRelationship == null,
    );

    if (!mounted) return;

    setState(() => _isSaving = false);

    if (result.isSuccess &&
        result.profile != null &&
        ParentProfileService.canProceedToConnectStudent(result.profile)) {
      Navigator.of(context).pop<ParentProfileData>(result.profile);
      return;
    }

    setState(() {
      _errorText =
          result.errorMessage ??
          'Could not save your profile right now. Please try again.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return InvertedHeaderScaffold(
      headerHeight: 88,
      header: PageHeader(
        title: 'Your Profile',
        onBack: _isSaving ? null : () => Navigator.of(context).maybePop(),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Center(
            child: Container(
              width: 84,
              height: 84,
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.person_outline_rounded,
                size: 38,
                color: theme.colorScheme.primary,
              ),
            ),
          ),
          const SizedBox(height: 20),
          Text(
            'Enter your full name',
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Your name will appear in your student’s linking request so they can recognize and approve your connection.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 20),
          SurfaceCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Full Name',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _nameController,
                  enabled: !_isSaving,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.done,
                  maxLength: ParentProfileService.maxFullNameLength,
                  decoration: const InputDecoration(
                    hintText: 'Enter your full name',
                    counterText: '',
                  ),
                  onChanged: (_) {
                    setState(() {
                      _errorText = null;
                    });
                  },
                  onSubmitted: (_) {
                    if (_canSubmit) {
                      _handleSaveAndContinue();
                    }
                  },
                ),
                const SizedBox(height: 16),
                Text(
                  'Relationship (Optional)',
                  style: theme.textTheme.titleSmall?.copyWith(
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
                        selected: _selectedRelationship == rel,
                        onSelected: _isSaving
                            ? null
                            : (selected) {
                                setState(() {
                                  _selectedRelationship = selected ? rel : null;
                                });
                              },
                      ),
                  ],
                ),
              ],
            ),
          ),
          if (_errorText != null) ...[
            const SizedBox(height: 12),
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
                      _errorText!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 20),
          AppActionButton(
            onPressed: _canSubmit ? _handleSaveAndContinue : null,
            isLoading: _isSaving,
            label: 'Save and Continue',
            tone: ActionButtonTone.info,
          ),
        ],
      ),
    );
  }
}
