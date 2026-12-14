// ==============================================================================
// Lisko Mobile Safety Application - Trusted Contacts Directory
// File: lib/screens/contacts_tab.dart
//
// Role & Architectural Context:
// Emergency contacts management view (`ContactsTab`). Coordinates trusted SMS
// recipients, displays the high-priority Primary Emergency Contact card, renders
// secondary contacts with deletion options, and hosts bottom sheet modals for
// editing, importing, and adding contacts.
//
// State Synchronization & Modal Architecture:
// - SharedPreferences Persistence: Automatically queries `LocalStorageService.readContacts()`
//   on initialization and immediately persists additions, edits, or removals.
// - Primary Emergency Contact Card: Features a soft crimson background (`#FFF2F3`),
//   pill badge indicator, circular avatar with initials, and a three-dots (`⋮`)
//   options menu triggering `EditContactBottomSheet`.
// - Phone Contacts Import: `ImportContactsBottomSheet` presents mock device contacts
//   (Dianne, Elly, ash, Rothen, Rainn) for rapid single-tap contact imports.
// - Add Contact Modal: `AddNewContactBottomSheet` includes Full Name, Relationship chips,
//   and the smart Philippine phone input container (`PhilippinePhoneInputField`) with
//   dynamic button activation upon valid input.
//
// ISO/IEC 25010 Software Quality Standards Alignment:
// - Functional Suitability & Privacy: Zero-surveillance local persistence protects
//   student contact lists from external exposure.
// - Usability: Standardized 48dp minimum interactive touch targets, clear confirmation
//   feedback, and seamless modal transitions without UI overflow.
// ==============================================================================

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:permission_handler/permission_handler.dart';

import '../constants/app_colors.dart';
import '../constants/app_icons.dart';
import '../services/auth_service.dart';
import '../services/firebase_service.dart';
import '../services/local_storage_service.dart';
import '../widgets/action_buttons.dart';
import '../widgets/app_icon.dart';
import '../widgets/inverted_header_scaffold.dart';
import 'home_tab.dart';
import 'onboarding_flow.dart';

/// Tab displaying the user's trusted contacts directory with real-time state synchronization,
/// primary emergency card, edit popup menu, and modal bottom sheets.
class ContactsTab extends StatefulWidget {
  static bool isSessionUnlocked = false;

  final GlobalKey? addContactKey;
  final GlobalKey? importContactsKey;
  final bool isSelected;

  const ContactsTab({
    super.key,
    this.addContactKey,
    this.importContactsKey,
    this.isSelected = false,
  });

  @override
  State<ContactsTab> createState() => _ContactsTabState();
}

class _ContactsTabState extends State<ContactsTab> with WidgetsBindingObserver {
  final LocalStorageService _storage = const LocalStorageService();
  List<ContactPerson> _contacts = [];
  bool _isLoading = true;
  bool _protectContactsEnabled = false;
  bool _isUnlocked = false;
  bool _isAuthenticating = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadContactsAndProtectionState();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didUpdateWidget(ContactsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isSelected && !oldWidget.isSelected) {
      _loadContactsAndProtectionState();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      ContactsTab.isSessionUnlocked = false;
      if (_protectContactsEnabled && mounted) {
        setState(() {
          _isUnlocked = false;
        });
      }
    } else if (state == AppLifecycleState.resumed) {
      _loadContactsAndProtectionState();
    }
  }

  Future<void> _loadContactsAndProtectionState() async {
    final studentUid = await FirebaseService().ensureAnonymousAuth();
    final loaded = await _storage.readContacts(studentUid: studentUid);
    final protectEnabled = await _storage.readProtectContactsEnabled();
    if (mounted) {
      setState(() {
        _contacts = loaded;
        _isLoading = false;
        _protectContactsEnabled = protectEnabled;
        _isUnlocked = !protectEnabled || ContactsTab.isSessionUnlocked;
      });
    }
  }

  Future<void> _triggerDeviceAuth() async {
    if (_isAuthenticating || !_protectContactsEnabled) return;
    _isAuthenticating = true;

    final success = await AuthService.authenticate(
      reason: 'Authenticate to view and manage trusted emergency contacts',
    );

    _isAuthenticating = false;

    if (mounted) {
      setState(() {
        _isUnlocked = success;
      });
      if (success) {
        ContactsTab.isSessionUnlocked = true;
      }
    }
  }

  Future<void> _updateContacts(List<ContactPerson> updated) async {
    final studentUid = await FirebaseService().ensureAnonymousAuth();
    final saved = await _storage.saveContacts(updated, studentUid: studentUid);
    if (!mounted) return;
    if (!saved) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Could not save contacts because your Student session is not signed in. Please try again.',
          ),
        ),
      );
      return;
    }
    setState(() => _contacts = updated);
  }

  void _openEditContactModal(ContactPerson contact, int index) {
    showModalBottomSheet<ContactPerson>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => EditContactBottomSheet(
        contact: contact,
        onSaved: (edited) {
          final updated = List<ContactPerson>.from(_contacts);
          updated[index] = edited;
          _updateContacts(updated);
        },
      ),
    );
  }

  void _setAsPrimaryContact(ContactPerson selectedContact) {
    final List<ContactPerson> updated = List<ContactPerson>.from(_contacts);
    updated.removeWhere(
      (c) =>
          c.name == selectedContact.name &&
          ContactPerson.isSamePhoneNumber(c.phone, selectedContact.phone),
    );
    updated.insert(0, selectedContact);
    _updateContacts(updated);

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${selectedContact.name} is now your Primary Emergency Contact.',
          ),
          backgroundColor: const Color(0xFF4CAF50),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  bool get _isTestMode {
    final binding = WidgetsBinding.instance.runtimeType.toString();
    return binding.contains('TestWidgetsFlutterBinding') ||
        binding.contains('AutomatedTestWidgetsFlutterBinding');
  }

  Future<void> _openImportModal() async {
    if (_contacts.length >= 5) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'You can add up to 5 emergency contacts. Remove a contact to add a new one.',
          ),
        ),
      );
      return;
    }

    // 1. Show custom rationale modal first
    final allowed = await showDialog<bool>(
      context: context,
      builder: (_) => const ContactsPermissionModal(),
    );
    if (!mounted || allowed != true) return;

    // 2. Check current system permission status
    if (!_isTestMode) {
      final status = await Permission.contacts.status;
      if (status.isPermanentlyDenied) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text(
                'Contacts permission is permanently denied. Please enable it in settings.',
              ),
              action: SnackBarAction(
                label: 'Settings',
                onPressed: () => openAppSettings(),
              ),
            ),
          );
        }
        return;
      }

      // 3. Request native Android permission
      final requested = await Permission.contacts.request();
      if (!requested.isGranted) return;
    }

    if (!mounted) return;

    // 4. Proceed to selection
    final ContactPerson? selected = await showModalBottomSheet<ContactPerson>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => ContactSelectionBottomSheet(
        onContactSelected: (contact) => Navigator.pop(ctx, contact),
      ),
    );

    if (selected != null && mounted) {
      // Step 2: Select Relationship
      final ContactPerson? confirmed =
          await showModalBottomSheet<ContactPerson>(
            context: context,
            isScrollControlled: true,
            backgroundColor: Colors.transparent,
            builder: (ctx) => SelectRelationshipBottomSheet(contact: selected),
          );

      if (confirmed != null && mounted) {
        if (_contacts.length >= 5) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('You can add up to 5 emergency contacts.'),
            ),
          );
          return;
        }
        final updated = List<ContactPerson>.from(_contacts);
        if (!updated.any(
          (c) => ContactPerson.isSamePhoneNumber(c.phone, confirmed.phone),
        )) {
          updated.add(confirmed);
          _updateContacts(updated);

          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Imported ${confirmed.name} successfully'),
              ),
            );
          }
        } else {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Contact already exists in your trusted list'),
              ),
            );
          }
        }
      }
    }
  }

  void _openAddContactModal() {
    if (_contacts.length >= 5) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('You can add up to 5 emergency contacts.'),
        ),
      );
      return;
    }

    showModalBottomSheet<ContactPerson>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => AddNewContactBottomSheet(
        onAdded: (newContact) {
          if (_contacts.length >= 5) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('You can add up to 5 emergency contacts.'),
              ),
            );
            return;
          }
          if (!_contacts.any(
            (c) => ContactPerson.isSamePhoneNumber(c.phone, newContact.phone),
          )) {
            final updated = List<ContactPerson>.from(_contacts)
              ..add(newContact);
            _updateContacts(updated);
          } else {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Contact already exists in your trusted list'),
              ),
            );
          }
        },
      ),
    );
  }

  Future<void> _removeContact(int index) async {
    if (index <= 0 || index >= _contacts.length) return;

    final contact = _contacts[index];
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) {
        return AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          contentPadding: const EdgeInsets.all(24),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: const BoxDecoration(
                  color: AppColors.primaryContainer,
                  shape: BoxShape.circle,
                ),
                child: const Center(
                  child: AppIcon.card(
                    AppIcons.deleteOutline,
                    color: AppColors.primary,
                    semanticIcon: Icons.delete_outline_rounded,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Remove Contact',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: AppColors.header,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Are you sure you want to remove ${contact.name} from your trusted contacts?',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 14,
                  height: 1.45,
                  color: AppColors.body,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 24),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 48,
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        style: OutlinedButton.styleFrom(
                          side: const BorderSide(color: AppColors.border),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: const Text(
                          'Cancel',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: AppColors.header,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: GradientButton(
                      label: 'Remove',
                      height: 48,
                      onPressed: () => Navigator.pop(ctx, true),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );

    if (confirmed == true && mounted) {
      final updated = List<ContactPerson>.from(_contacts)..removeAt(index);
      _updateContacts(updated);
    }
  }

  Widget _buildLockedContactsView() {
    return Column(
      children: [
        ContactsHeader(
          contactCount: _contacts.length,
          onAddTap: () {},
          addKey: widget.addContactKey,
        ),
        Expanded(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32.0),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 72,
                    height: 72,
                    decoration: const BoxDecoration(
                      color: AppColors.primaryContainer,
                      shape: BoxShape.circle,
                    ),
                    child: const Center(
                      child: Icon(
                        Icons.lock_rounded,
                        color: AppColors.primary,
                        size: 36,
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    'Contacts Protected',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: AppColors.header,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Authenticate using your device security to view and manage trusted emergency contacts.',
                    textAlign: TextAlign.center,
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                      color: AppColors.body,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 28),
                  SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: ElevatedButton.icon(
                      onPressed: _triggerDeviceAuth,
                      icon: const Icon(Icons.lock_open_rounded, size: 20),
                      label: Text(
                        'Unlock with Device Security',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        elevation: 0,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Center(
        child: CircularProgressIndicator(color: AppColors.primary),
      );
    }

    if (_protectContactsEnabled && !_isUnlocked) {
      return _buildLockedContactsView();
    }

    final primaryContact = _contacts.isNotEmpty
        ? _contacts.first
        : const ContactPerson(
            name: 'Maria Santos',
            phone: '+63 917 123 4567',
            initials: 'MS',
            relationship: 'Mother',
          );

    final secondaryContacts = _contacts.length > 1
        ? _contacts.sublist(1)
        : <ContactPerson>[];

    return InvertedHeaderScaffold(
      headerHeight: 68,
      header: StudentPageHeader(
        title: 'Trusted Contacts',
        subtitle: '${_contacts.length} Contacts Active | SMS recipient',
        trailing: FilledButton.icon(
          key: widget.addContactKey,
          onPressed: _openAddContactModal,
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFFEF4444),
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          icon: const Icon(Icons.add_rounded, size: 16),
          label: Text(
            'Add',
            style: GoogleFonts.plusJakartaSans(
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
      body: SingleChildScrollView(
        physics: const ClampingScrollPhysics(),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Primary Emergency Recipients Card matching image_6c39af.png
              PrimaryEmergencyContactCard(
                contact: primaryContact,
                onEditTap: () => _openEditContactModal(primaryContact, 0),
              ),
              const SizedBox(height: 16),
              // Outline Import from Contacts Button
              SizedBox(
                key: widget.importContactsKey,
                width: double.infinity,
                height: 50,
                child: OutlinedButton.icon(
                  onPressed: _openImportModal,
                  icon: const AppIcon.standard(
                    AppIcons.contacts,
                    color: AppColors.header,
                    size: 20,
                    semanticIcon: Icons.contacts_rounded,
                  ),
                  label: Text(
                    'Import from Contacts',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: AppColors.header,
                    ),
                  ),
                  style: OutlinedButton.styleFrom(
                    backgroundColor: Colors.white,
                    side: const BorderSide(
                      color: Color(0xFFCBD5E1),
                      width: 1.2,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
              if (secondaryContacts.isNotEmpty) ...[
                const SizedBox(height: 24),
                Text(
                  'OTHER TRUSTED CONTACTS',
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppColors.body,
                    letterSpacing: 1.1,
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  decoration: BoxDecoration(
                    color: AppColors.card,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AppColors.border),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x0A000000),
                        blurRadius: 10,
                        offset: Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Column(
                    children: [
                      for (
                        int i = 0;
                        i < secondaryContacts.length;
                        i++
                      ) ...[
                        SecondaryContactListItem(
                          contact: secondaryContacts[i],
                          onEdit: () => _openEditContactModal(
                            secondaryContacts[i],
                            i + 1,
                          ),
                          onRemove: () => _removeContact(i + 1),
                          onSetPrimary: () =>
                              _setAsPrimaryContact(secondaryContacts[i]),
                        ),
                        if (i < secondaryContacts.length - 1)
                          const Divider(
                            height: 1,
                            thickness: 1,
                            color: AppColors.border,
                          ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Top Dark Navy App Bar with Group icon, Trusted Contacts title, subtitle, and solid Crimson [+ Add] button.
class ContactsHeader extends StatelessWidget {
  const ContactsHeader({
    super.key,
    required this.contactCount,
    required this.onAddTap,
    this.addKey,
  });

  final int contactCount;
  final VoidCallback onAddTap;
  final Key? addKey;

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
                    AppIcons.people,
                    color: Colors.white,
                    semanticIcon: Icons.group_rounded,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Trusted Contacts',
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
                        '$contactCount Contacts Active | SMS recipient',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: const Color(0xFF94A3B8),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Material(
                  key: addKey,
                  color: AppColors.primary,
                  borderRadius: BorderRadius.circular(20),
                  child: InkWell(
                    key: const Key('add_contact_button'),
                    borderRadius: BorderRadius.circular(20),
                    onTap: onAddTap,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      alignment: Alignment.center,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.add_rounded,
                            size: 16,
                            color: Colors.white,
                          ),
                          const SizedBox(width: 3),
                          Text(
                            'Add',
                            style: GoogleFonts.plusJakartaSans(
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ),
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

/// Primary Emergency Contact card with soft crimson tint, pill badge, crimson avatar, and three-dots menu.
class PrimaryEmergencyContactCard extends StatelessWidget {
  const PrimaryEmergencyContactCard({
    super.key,
    required this.contact,
    required this.onEditTap,
  });

  final ContactPerson contact;
  final VoidCallback onEditTap;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 16),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF2F3),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFFFCDD2), width: 1.2),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0CDB2B38),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFDAD8),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.shield_rounded,
                      size: 13,
                      color: AppColors.primary,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      'Primary Emergency Contact',
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: AppColors.primary,
                      ),
                    ),
                  ],
                ),
              ),
              PopupMenuButton<String>(
                icon: const Icon(
                  Icons.more_vert_rounded,
                  color: AppColors.body,
                  size: 20,
                ),
                tooltip: 'Contact options',
                padding: EdgeInsets.zero,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                elevation: 4,
                color: Colors.white,
                onSelected: (value) {
                  if (value == 'edit') {
                    onEditTap();
                  }
                },
                itemBuilder: (ctx) => [
                  PopupMenuItem<String>(
                    value: 'edit',
                    child: Row(
                      children: [
                        const Icon(
                          Icons.edit_outlined,
                          size: 18,
                          color: AppColors.header,
                        ),
                        const SizedBox(width: 10),
                        Text(
                          'Edit Contact',
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: AppColors.header,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: const BoxDecoration(
                  color: AppColors.primary,
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: Text(
                  contact.initials,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      contact.name,
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        color: AppColors.header,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${contact.relationship} | ${contact.phone}',
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: AppColors.body,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Secondary contact row item in the list.
class SecondaryContactListItem extends StatelessWidget {
  const SecondaryContactListItem({
    super.key,
    required this.contact,
    required this.onEdit,
    required this.onRemove,
    required this.onSetPrimary,
  });

  final ContactPerson contact;
  final VoidCallback onEdit;
  final VoidCallback onRemove;
  final VoidCallback onSetPrimary;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: const BoxDecoration(
              color: Color(0xFFFFDAD8),
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: Text(
              contact.initials,
              style: GoogleFonts.plusJakartaSans(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: AppColors.primary,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  contact.name,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: AppColors.header,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${contact.relationship} | ${contact.phone}',
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: AppColors.body,
                  ),
                ),
              ],
            ),
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert_rounded, color: AppColors.body),
            onSelected: (value) {
              if (value == 'setPrimary') onSetPrimary();
              if (value == 'edit') onEdit();
              if (value == 'remove') onRemove();
            },
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            itemBuilder: (context) => [
              const PopupMenuItem(
                value: 'setPrimary',
                child: Row(
                  children: [
                    Icon(Icons.star_rounded, size: 20, color: Colors.amber),
                    SizedBox(width: 12),
                    Text(
                      'Set as Primary',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: AppColors.header,
                      ),
                    ),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'edit',
                child: Row(
                  children: [
                    Icon(Icons.edit_rounded, size: 20, color: AppColors.header),
                    SizedBox(width: 12),
                    Text(
                      'Edit',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: AppColors.header,
                      ),
                    ),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'remove',
                child: Row(
                  children: [
                    Icon(
                      Icons.delete_outline_rounded,
                      size: 20,
                      color: AppColors.primary,
                    ),
                    SizedBox(width: 12),
                    Text(
                      'Remove',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: AppColors.primary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Edit Contact Modal Bottom Sheet matching image_6c410d.png
class EditContactBottomSheet extends StatefulWidget {
  const EditContactBottomSheet({
    super.key,
    required this.contact,
    required this.onSaved,
  });

  final ContactPerson contact;
  final ValueChanged<ContactPerson> onSaved;

  @override
  State<EditContactBottomSheet> createState() => _EditContactBottomSheetState();
}

class _EditContactBottomSheetState extends State<EditContactBottomSheet> {
  late final TextEditingController _nameController;
  late final TextEditingController _phoneController;
  late final TextEditingController _otherRelController;
  late String _relationship;
  String? _nameError;
  String? _phoneError;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.contact.name);

    // Extract raw 10 digits from existing formatted phone
    final rawDigits = widget.contact.phone.replaceAll(RegExp(r'\D'), '');
    final tenDigits = rawDigits.startsWith('63')
        ? rawDigits.substring(2)
        : rawDigits;
    _phoneController = TextEditingController(text: tenDigits);

    final rel = widget.contact.relationship;
    if (rel == 'Mother' || rel == 'Father' || rel == 'Parent') {
      _relationship = 'Parent';
      _otherRelController = TextEditingController();
    } else if (rel == 'Guardian') {
      _relationship = 'Guardian';
      _otherRelController = TextEditingController();
    } else if (rel == 'Other' || rel == 'Others') {
      _relationship = 'Others';
      _otherRelController = TextEditingController();
    } else {
      _relationship = 'Others';
      _otherRelController = TextEditingController(text: rel);
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _otherRelController.dispose();
    super.dispose();
  }

  void _handleSave() {
    final rawName = _nameController.text;
    final name = rawName.trim().replaceAll(RegExp(r'\s+'), ' ');
    final digits = _phoneController.text.replaceAll(RegExp(r'\D'), '');

    setState(() {
      _nameError = validateFullName(rawName);
      if (digits.isEmpty) {
        _phoneError = 'Phone number is required';
      } else if (digits.length != 10 || !digits.startsWith('9')) {
        _phoneError = 'Must be a 10-digit number starting with 9';
      } else {
        _phoneError = null;
      }
    });

    if (_nameError != null || _phoneError != null) return;

    String finalRel = _relationship;
    if (_relationship == 'Others' || _relationship == 'Other') {
      final customText = _otherRelController.text.trim().replaceAll(
        RegExp(r'\s+'),
        ' ',
      );
      final customError = validateCustomRelationship(customText);
      if (customError != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(customError),
            backgroundColor: AppColors.primary,
          ),
        );
        return;
      }
      finalRel = customText;
    }

    final formattedPhone = '+63 $digits';
    final initials = ContactPerson.computeInitials(name);

    widget.onSaved(
      ContactPerson(
        name: name,
        phone: formattedPhone,
        initials: initials,
        relationship: finalRel,
      ),
    );
    Navigator.pop(context);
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
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Edit Contact',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          color: AppColors.header,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'Emergency SMS recipient',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: AppColors.body,
                        ),
                      ),
                    ],
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    tooltip: 'Close',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 32,
                      height: 32,
                    ),
                    icon: const Icon(
                      Icons.close_rounded,
                      color: AppColors.body,
                      size: 22,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              // Full Name field
              Text(
                'Full Name',
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppColors.body,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _nameController,
                decoration: InputDecoration(
                  prefixIcon: const Icon(
                    Icons.person_outline_rounded,
                    color: AppColors.body,
                    size: 20,
                  ),
                  errorText: _nameError,
                  filled: true,
                  fillColor: AppColors.canvas,
                  contentPadding: const EdgeInsets.symmetric(
                    vertical: 14,
                    horizontal: 14,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: AppColors.border),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: AppColors.border),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              // Relationship selection chips
              Text(
                'Relationship',
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppColors.body,
                ),
              ),
              const SizedBox(height: 8),
              RelationshipChips(
                selected: _relationship,
                onChanged: (val) => setState(() => _relationship = val),
              ),
              if (_relationship == 'Others' || _relationship == 'Other') ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _otherRelController,
                  decoration: InputDecoration(
                    hintText: 'e.g., Friend',
                    hintStyle: GoogleFonts.plusJakartaSans(
                      color: AppColors.body,
                      fontSize: 14,
                    ),
                    filled: true,
                    fillColor: AppColors.canvas,
                    contentPadding: const EdgeInsets.symmetric(
                      vertical: 12,
                      horizontal: 14,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: AppColors.border),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              // Phone number input
              Text(
                'Phone Number',
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppColors.body,
                ),
              ),
              const SizedBox(height: 8),
              PhilippinePhoneInputField(
                controller: _phoneController,
                hasError: _phoneError != null,
                onChanged: (_) {
                  if (_phoneError != null) {
                    setState(() => _phoneError = null);
                  }
                },
              ),
              if (_phoneError != null) ...[
                const SizedBox(height: 5),
                Text(
                  _phoneError!,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: AppColors.primary,
                  ),
                ),
              ],
              const SizedBox(height: 22),
              // Save Changes Action Button
              GradientButton(label: 'Save Changes', onPressed: _handleSave),
            ],
          ),
        ),
      ),
    );
  }
}

/// Add New Contact Bottom Sheet matching image_6c44f3.png
class AddNewContactBottomSheet extends StatefulWidget {
  const AddNewContactBottomSheet({super.key, required this.onAdded});

  final ValueChanged<ContactPerson> onAdded;

  @override
  State<AddNewContactBottomSheet> createState() =>
      _AddNewContactBottomSheetState();
}

class _AddNewContactBottomSheetState extends State<AddNewContactBottomSheet> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _phoneController = TextEditingController();
  final TextEditingController _otherRelController = TextEditingController();
  String _relationship = 'Parent';
  bool _isValid = false;

  @override
  void initState() {
    super.initState();
    _nameController.addListener(_validateInputs);
    _phoneController.addListener(_validateInputs);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _otherRelController.dispose();
    super.dispose();
  }

  void _validateInputs() {
    final rawName = _nameController.text;
    final digits = _phoneController.text.replaceAll(RegExp(r'\D'), '');
    final nameValid = validateFullName(rawName) == null;
    final valid = nameValid && digits.length == 10 && digits.startsWith('9');
    if (valid != _isValid) {
      setState(() => _isValid = valid);
    }
  }

  void _handleAdd() {
    if (!_isValid) return;

    final rawName = _nameController.text;
    final name = rawName.trim().replaceAll(RegExp(r'\s+'), ' ');
    final digits = _phoneController.text.replaceAll(RegExp(r'\D'), '');

    final nameErr = validateFullName(rawName);
    if (nameErr != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(nameErr), backgroundColor: AppColors.primary),
      );
      return;
    }

    String finalRel = _relationship;
    if (_relationship == 'Others' || _relationship == 'Other') {
      final customText = _otherRelController.text.trim().replaceAll(
        RegExp(r'\s+'),
        ' ',
      );
      final customError = validateCustomRelationship(customText);
      if (customError != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(customError),
            backgroundColor: AppColors.primary,
          ),
        );
        return;
      }
      finalRel = customText;
    }

    final formattedPhone = '+63 $digits';
    final initials = ContactPerson.computeInitials(name);

    widget.onAdded(
      ContactPerson(
        name: name,
        phone: formattedPhone,
        initials: initials,
        relationship: finalRel,
      ),
    );
    Navigator.pop(context);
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
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Add New Contact',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          color: AppColors.header,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'Emergency SMS recipient',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: AppColors.body,
                        ),
                      ),
                    ],
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    tooltip: 'Close',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 32,
                      height: 32,
                    ),
                    icon: const Icon(
                      Icons.close_rounded,
                      color: AppColors.body,
                      size: 22,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              // Full Name field
              Text(
                'Full Name',
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppColors.body,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _nameController,
                decoration: InputDecoration(
                  hintText: 'e.g., Mom',
                  hintStyle: GoogleFonts.plusJakartaSans(
                    color: const Color(0xFF94A3B8),
                    fontSize: 14,
                  ),
                  prefixIcon: const Icon(
                    Icons.person_outline_rounded,
                    color: AppColors.body,
                    size: 20,
                  ),
                  filled: true,
                  fillColor: AppColors.canvas,
                  contentPadding: const EdgeInsets.symmetric(
                    vertical: 14,
                    horizontal: 14,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: AppColors.border),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: AppColors.border),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              // Relationship selection chips
              Text(
                'Relationship',
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppColors.body,
                ),
              ),
              const SizedBox(height: 8),
              RelationshipChips(
                selected: _relationship,
                onChanged: (val) => setState(() => _relationship = val),
              ),
              if (_relationship == 'Others' || _relationship == 'Other') ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _otherRelController,
                  decoration: InputDecoration(
                    hintText: 'e.g., Friend',
                    hintStyle: GoogleFonts.plusJakartaSans(
                      color: AppColors.body,
                      fontSize: 14,
                    ),
                    filled: true,
                    fillColor: AppColors.canvas,
                    contentPadding: const EdgeInsets.symmetric(
                      vertical: 12,
                      horizontal: 14,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: AppColors.border),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              // Phone number input
              Text(
                'Phone Number',
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppColors.body,
                ),
              ),
              const SizedBox(height: 8),
              PhilippinePhoneInputField(
                controller: _phoneController,
                hasError: false,
              ),
              const SizedBox(height: 24),
              // Add Contact Action Button (gradient when valid, grey when disabled)
              GradientButton(
                label: 'Add Contact',
                onPressed: _isValid ? _handleAdd : null,
                enabled: _isValid,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Philippine phone number input container with flag prefix, static +63, vertical divider, and zero-blocker.
class PhilippinePhoneInputField extends StatelessWidget {
  const PhilippinePhoneInputField({
    super.key,
    required this.controller,
    this.hasError = false,
    this.onChanged,
  });

  final TextEditingController controller;
  final bool hasError;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 52,
      decoration: BoxDecoration(
        color: AppColors.canvas,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: hasError ? AppColors.primary : const Color(0xFFE2E8F0),
          width: hasError ? 1.5 : 1.0,
        ),
      ),
      child: Row(
        children: [
          // Left Prefix Box: Flag indicator alongside +63 in bold navy
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const PhilippineFlagIndicator(),
                const SizedBox(width: 8),
                Text(
                  '+63',
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: AppColors.header,
                  ),
                ),
              ],
            ),
          ),
          Container(width: 1, height: 26, color: const Color(0xFFE2E8F0)),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              controller: controller,
              keyboardType: TextInputType.phone,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                PhilippinePhoneInputFormatter(),
              ],
              onChanged: onChanged,
              style: GoogleFonts.plusJakartaSans(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: AppColors.header,
                letterSpacing: 0.5,
              ),
              decoration: const InputDecoration(
                hintText: '9XX XXX XXXX',
                hintStyle: TextStyle(
                  color: Color(0xFF94A3B8),
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.5,
                ),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                errorBorder: InputBorder.none,
                focusedErrorBorder: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(vertical: 14),
              ),
            ),
          ),
          const SizedBox(width: 12),
        ],
      ),
    );
  }
}
