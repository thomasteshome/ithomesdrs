import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../change_password.dart';
import '../profile_edit.dart';
import 'app_ui.dart';

/// Reusable top-right avatar button for every role (Dean, Department Head,
/// Expert / Tech Submission).
///
/// It loads the signed-in user's own `users/{uid}` record and shows their
/// photo with an initials/icon fallback. Tapping it opens a shared account
/// menu with:
///   * Edit Profile  — the shared [ProfileEditDialog] (photo upload included)
///   * Change Password — the shared [ChangePasswordDialog]
///   * Logout Account  — confirmation, then `FirebaseAuth.signOut()`
///
/// Any dashboard can drop this into its header; [onProfileChanged] lets the
/// host refresh name/department text it renders elsewhere.
class UserAccountMenuButton extends StatefulWidget {
  final double radius;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final ValueChanged<ProfileEditResult>? onProfileChanged;

  const UserAccountMenuButton({
    super.key,
    this.radius = 18,
    this.backgroundColor,
    this.foregroundColor,
    this.onProfileChanged,
  });

  @override
  State<UserAccountMenuButton> createState() => _UserAccountMenuButtonState();
}

class _UserAccountMenuButtonState extends State<UserAccountMenuButton> {
  String _name = '';
  String _email = '';
  String _department = '';
  String _roleLabel = '';
  String? _photoUrl;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final user = FirebaseAuth.instance.currentUser;
    _name = (user?.displayName ?? '').trim();
    _email = user?.email ?? '';
    _photoUrl = user?.photoURL;
    profileRevision.addListener(_reloadProfile);
    _loadProfile();
  }

  @override
  void dispose() {
    profileRevision.removeListener(_reloadProfile);
    super.dispose();
  }

  // A profile was saved (from this menu or the Settings card): re-read it so
  // the avatar and menu reflect the new name/photo right away.
  void _reloadProfile() {
    if (!mounted) return;
    _loadProfile();
  }

  Future<void> _loadProfile() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    try {
      final doc = await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .get();
      final data = doc.data() ?? const <String, dynamic>{};
      final name = (data['fullName'] ??
              data['name'] ??
              user.displayName ??
              _name)
          .toString()
          .trim();
      final photo = (data['photoUrl'] ??
              data['photoURL'] ??
              user.photoURL ??
              '')
          .toString()
          .trim();
      if (!mounted) return;
      setState(() {
        _name = name;
        _email = user.email ?? _email;
        _department = (data['department'] ?? data['dept'] ?? '')
            .toString()
            .trim();
        _roleLabel = profileRoleLabel(data['role']?.toString());
        _photoUrl = photo.isEmpty ? null : photo;
      });
    } catch (_) {
      // Keep the Auth-derived fallback; a missing profile must not break the
      // header or log errors to the console.
    }
  }

  Future<void> _openMenu() async {
    if (_busy) return;
    final action = await showDialog<String>(
      context: context,
      builder: (_) => _AccountMenuDialog(
        name: _name.isEmpty ? 'Signed-in User' : _name,
        email: _email,
        department: _department,
        roleLabel: _roleLabel,
        photoUrl: _photoUrl,
        backgroundColor:
            widget.backgroundColor ?? AppPalette.primary,
        foregroundColor:
            widget.foregroundColor ?? Colors.white,
      ),
    );
    if (!mounted || action == null) return;

    switch (action) {
      case 'edit':
        await _editProfile();
      case 'password':
        await _changePassword();
      case 'logout':
        await _logout();
    }
  }

  Future<void> _editProfile() async {
    final result = await showProfileEditDialog(context);
    if (!mounted || result == null) return;
    setState(() {
      _name = result.fullName;
      _photoUrl = result.photoUrl;
      if (result.department.isNotEmpty) _department = result.department;
    });
    widget.onProfileChanged?.call(result);
    _snack('Profile updated successfully.');
  }

  Future<void> _changePassword() async {
    final changed = await showChangePasswordDialog(context);
    if (!mounted) return;
    if (changed) _snack('Password updated successfully.');
  }

  Future<void> _logout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Text('Logout Account'),
        content: const Text('Are you sure you want to sign out?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel',
                style: TextStyle(color: AppPalette.textMuted)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Logout',
                style: TextStyle(color: Color(0xFFDC2626))),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busy = true);
    try {
      await FirebaseAuth.instance.signOut();
      // AuthGate in main.dart swaps back to the login screen.
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _snack('Logout failed: $e', error: true);
    }
  }

  void _snack(String message, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        backgroundColor: error ? const Color(0xFFDC2626) : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: _name.isEmpty ? 'Account' : 'Account · $_name',
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: _openMenu,
        // Keep the circular hit target comfortable (44px) without letting
        // the avatar touch or overflow its header slot.
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: ProfileAvatar(
            photoUrl: _photoUrl,
            name: _name,
            radius: widget.radius,
            backgroundColor:
                widget.backgroundColor ?? AppPalette.primary,
            foregroundColor: widget.foregroundColor ?? Colors.white,
          ),
        ),
      ),
    );
  }
}

/// The account menu shown from [UserAccountMenuButton]. Pops the selected
/// action string (`edit`, `password`, `logout`) or null when dismissed.
class _AccountMenuDialog extends StatelessWidget {
  final String name;
  final String email;
  final String department;
  final String roleLabel;
  final String? photoUrl;
  final Color backgroundColor;
  final Color foregroundColor;

  const _AccountMenuDialog({
    required this.name,
    required this.email,
    required this.department,
    required this.roleLabel,
    required this.photoUrl,
    required this.backgroundColor,
    required this.foregroundColor,
  });

  @override
  Widget build(BuildContext context) {
    final subtitle = <String>[
      if (roleLabel.isNotEmpty) roleLabel,
      if (department.isNotEmpty) department,
    ].join(' · ');

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      contentPadding: const EdgeInsets.fromLTRB(0, 22, 0, 8),
      titlePadding: const EdgeInsets.fromLTRB(24, 22, 24, 0),
      title: const Row(
        children: [
          Icon(Icons.account_circle_outlined,
              color: AppPalette.primary, size: 26),
          SizedBox(width: 10),
          Expanded(
            child: Text('My Account', textAlign: TextAlign.center),
          ),
        ],
      ),
      content: SizedBox(
        width: AppPalette.dialogWidth(context, max: 380),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ProfileAvatar(
              photoUrl: photoUrl,
              name: name,
              radius: 34,
              backgroundColor: backgroundColor,
              foregroundColor: foregroundColor,
            ),
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(
                name,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: AppPalette.textPrimary,
                ),
              ),
            ),
            if (email.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                email,
                textAlign: TextAlign.center,
                style: const TextStyle(
                    fontSize: 12, color: AppPalette.textMuted),
              ),
            ],
            if (subtitle.isNotEmpty) ...[
              const SizedBox(height: 6),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: AppPalette.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  subtitle,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: AppPalette.primary,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 18),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.manage_accounts_rounded,
                  color: AppPalette.primary),
              title: const Text('Edit Profile'),
              subtitle: const Text('Name, photo, phone and department'),
              onTap: () => Navigator.pop(context, 'edit'),
            ),
            ListTile(
              leading: const Icon(Icons.lock_reset_rounded,
                  color: AppPalette.primary),
              title: const Text('Change Password'),
              subtitle: const Text('Update your sign-in password'),
              onTap: () => Navigator.pop(context, 'password'),
            ),
            ListTile(
              leading:
                  const Icon(Icons.logout_rounded, color: Color(0xFFDC2626)),
              title: const Text('Logout Account',
                  style: TextStyle(color: Color(0xFFDC2626))),
              onTap: () => Navigator.pop(context, 'logout'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close',
              style: TextStyle(color: AppPalette.textMuted)),
        ),
      ],
    );
  }
}
