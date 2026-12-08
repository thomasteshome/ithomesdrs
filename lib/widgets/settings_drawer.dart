import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../change_password.dart';
import '../profile_edit.dart';

/// Shared account drawer used by any portal.
///
/// Shows the signed-in user's own name, role/department and avatar (loaded
/// from `users/{uid}` with an initials/icon fallback), then offers the shared
/// Edit Profile, Change Password and Logout flows.
class SettingsDrawer extends StatefulWidget {
  const SettingsDrawer({super.key});

  @override
  State<SettingsDrawer> createState() => _SettingsDrawerState();
}

class _SettingsDrawerState extends State<SettingsDrawer> {
  static const Color _gofaBlue = Color(0xFF1A237E);

  String _name = '';
  String _email = '';
  String _department = '';
  String _roleLabel = '';
  String? _photoUrl;

  @override
  void initState() {
    super.initState();
    final user = FirebaseAuth.instance.currentUser;
    _name = (user?.displayName ?? '').trim();
    _email = user?.email ?? '';
    _photoUrl = user?.photoURL;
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
        _department =
            (data['department'] ?? data['dept'] ?? '').toString().trim();
        _roleLabel = profileRoleLabel(data['role']?.toString());
        _photoUrl = photo.isEmpty ? null : photo;
      });
    } catch (_) {
      // Keep the Auth-derived fallback rather than failing the drawer.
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
  }

  Future<void> _changePassword() async {
    final changed = await showChangePasswordDialog(context);
    if (!mounted) return;
    if (changed) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Password updated successfully.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _logout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Logout'),
        content: const Text('Are you sure you want to sign out?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Logout', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    // AuthGate reacts to the sign-out and returns to the login screen.
    await FirebaseAuth.instance.signOut();
  }

  @override
  Widget build(BuildContext context) {
    return Drawer(
      child: Column(
        children: [
          UserAccountsDrawerHeader(
            decoration: const BoxDecoration(color: _gofaBlue),
            currentAccountPicture: ProfileAvatar(
              photoUrl: _photoUrl,
              name: _name,
              radius: 32,
              backgroundColor: Colors.white,
              foregroundColor: _gofaBlue,
            ),
            accountName: Text(
              _name.isEmpty ? 'Signed-in User' : _name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            accountEmail: Text(
              _email.isEmpty ? 'No Email' : _email,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (_roleLabel.isNotEmpty || _department.isNotEmpty)
            ListTile(
              leading: const Icon(Icons.badge_outlined),
              title: Text(
                [
                  if (_roleLabel.isNotEmpty) _roleLabel,
                  if (_department.isNotEmpty) _department,
                ].join(' · '),
              ),
              subtitle: const Text('Role · Department'),
            ),
          ListTile(
            leading: const Icon(Icons.manage_accounts_outlined),
            title: const Text('Edit Profile'),
            subtitle: const Text('Photo, name, phone and department'),
            onTap: _editProfile,
          ),
          ListTile(
            leading: const Icon(Icons.lock_reset),
            title: const Text('Change Password'),
            subtitle: const Text('Update your sign-in password'),
            onTap: _changePassword,
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.logout, color: Colors.red),
            title: const Text('Logout', style: TextStyle(color: Colors.red)),
            onTap: _logout,
          ),
          const Spacer(),
          const Padding(
            padding: EdgeInsets.all(16.0),
            child: Text(
              'FOMIS v1.0',
              style: TextStyle(color: Colors.grey, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}
