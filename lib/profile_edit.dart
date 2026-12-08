import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import 'widgets/app_ui.dart';

/// Bumped whenever a profile is saved. Widgets that display the signed-in
/// user's name/photo (the top-right avatar, drawers, headers) listen to this
/// so an edit made anywhere in the app refreshes them immediately.
final ValueNotifier<int> profileRevision = ValueNotifier<int>(0);

/// Updated profile values returned when the user saves the edit dialog.
class ProfileEditResult {
  final String fullName;
  final String? photoUrl;
  final String phone;
  final String department;
  final String roleLabel;

  const ProfileEditResult({
    required this.fullName,
    required this.photoUrl,
    required this.phone,
    required this.department,
    required this.roleLabel,
  });
}

/// Opens the shared profile editor for the signed-in user.
///
/// Returns the saved profile, or null if the user cancelled.
Future<ProfileEditResult?> showProfileEditDialog(BuildContext context) {
  return showDialog<ProfileEditResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const ProfileEditDialog(),
  );
}

/// Human-readable label for the Firestore `role` value.
String profileRoleLabel(String? rawRole) {
  switch ((rawRole ?? '').trim()) {
    case 'dean':
    case 'Dean':
      return 'Dean';
    case 'deptHead':
    case 'dept_head':
    case 'Department Head':
      return 'Department Head';
    case 'expert':
    case 'Expert':
      return 'Field Expert';
    default:
      final role = (rawRole ?? '').trim();
      return role.isEmpty ? 'Staff Member' : role;
  }
}

/// Circular avatar that shows [photoUrl] when it loads, and falls back to the
/// user's initials (or a person icon) for missing/broken images. The fallback
/// keeps layout stable — a failed network image never throws.
class ProfileAvatar extends StatelessWidget {
  final String? photoUrl;
  final String name;
  final double radius;
  final Color backgroundColor;
  final Color foregroundColor;

  const ProfileAvatar({
    super.key,
    required this.photoUrl,
    required this.name,
    this.radius = 20,
    this.backgroundColor = const Color(0xFFE0E7FF),
    this.foregroundColor = AppPalette.primary,
  });

  @override
  Widget build(BuildContext context) {
    final url = (photoUrl ?? '').trim();
    return CircleAvatar(
      radius: radius,
      backgroundColor: backgroundColor,
      child: ClipOval(
        child: url.isEmpty
            ? _fallback()
            : Image.network(
                url,
                width: radius * 2,
                height: radius * 2,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => _fallback(),
              ),
      ),
    );
  }

  Widget _fallback() {
    final initials = profileInitials(name);
    if (initials.isEmpty) {
      return Icon(
        Icons.person_rounded,
        color: foregroundColor,
        size: radius * 1.05,
      );
    }
    return Center(
      child: Text(
        initials,
        style: TextStyle(
          color: foregroundColor,
          fontWeight: FontWeight.w800,
          fontSize: radius * 0.72,
        ),
      ),
    );
  }
}

/// First letters of the first two name words, uppercased.
String profileInitials(String name) {
  final parts = name
      .trim()
      .split(RegExp(r'\s+'))
      .where((part) => part.isNotEmpty)
      .toList();
  if (parts.isEmpty) return '';
  if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
  return (parts.first.substring(0, 1) + parts[1].substring(0, 1))
      .toUpperCase();
}

/// Modal profile editor with photo upload, name/phone/department fields and a
/// read-only role badge. Uploads the chosen image to Firebase Storage under
/// `users/{uid}/avatar.<ext>` and saves the download URL on the Firestore
/// profile plus the Firebase Auth `photoURL`.
class ProfileEditDialog extends StatefulWidget {
  const ProfileEditDialog({super.key});

  @override
  State<ProfileEditDialog> createState() => _ProfileEditDialogState();
}

class _ProfileEditDialogState extends State<ProfileEditDialog> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _departmentCtrl = TextEditingController();
  final _roleCtrl = TextEditingController();

  bool _loading = true;
  bool _saving = false;
  String? _errorText;
  String? _photoUrl;
  Uint8List? _pickedBytes;
  String _pickedMime = 'image/jpeg';

  @override
  void initState() {
    super.initState();
    _loadProfile();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    _departmentCtrl.dispose();
    _roleCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadProfile() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorText = 'You are not signed in. Please sign in again.';
      });
      return;
    }

    try {
      final doc = await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .get();
      final data = doc.data() ?? const <String, dynamic>{};
      final name = (data['fullName'] ??
              data['name'] ??
              user.displayName ??
              '')
          .toString()
          .trim();
      final phone = (data['phone'] ?? data['phoneNumber'] ?? '').toString();
      final department = (data['department'] ?? '').toString();
      final url = _firstNonEmpty([
        data['photoUrl'],
        data['photoURL'],
        user.photoURL,
      ]);

      if (!mounted) return;
      setState(() {
        _nameCtrl.text = name;
        _phoneCtrl.text = phone;
        _departmentCtrl.text = department;
        _roleCtrl.text = profileRoleLabel(data['role']?.toString());
        _photoUrl = url;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorText = 'Could not load your profile: $e';
      });
    }
  }

  String? _firstNonEmpty(List<Object?> values) {
    for (final value in values) {
      final text = (value ?? '').toString().trim();
      if (text.isNotEmpty) return text;
    }
    return null;
  }

  Future<void> _pickPhoto() async {
    try {
      final picked = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 1200,
        maxHeight: 1200,
        imageQuality: 85,
      );
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      if (!mounted) return;
      if (bytes.isEmpty) {
        _showSnack('That image could not be read. Please choose another.');
        return;
      }
      setState(() {
        _pickedBytes = bytes;
        _pickedMime = _mimeOf(picked);
        _errorText = null;
      });
    } catch (e) {
      if (!mounted) return;
      _showSnack('Could not open the photo picker: $e');
    }
  }

  String _mimeOf(XFile file) {
    final declared = (file.mimeType ?? '').trim();
    if (declared.isNotEmpty) return declared;
    final name = file.name.toLowerCase();
    if (name.endsWith('.png')) return 'image/png';
    if (name.endsWith('.webp')) return 'image/webp';
    if (name.endsWith('.gif')) return 'image/gif';
    return 'image/jpeg';
  }

  String _extensionFor(String mime) {
    switch (mime) {
      case 'image/png':
        return 'png';
      case 'image/webp':
        return 'webp';
      case 'image/gif':
        return 'gif';
      default:
        return 'jpg';
    }
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _errorText = null;
    });

    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _errorText = 'You are not signed in. Please sign in again.';
      });
      return;
    }

    final name = _nameCtrl.text.trim();
    final phone = _phoneCtrl.text.trim();
    final department = _departmentCtrl.text.trim();

    try {
      var photoUrl = _photoUrl;

      // Upload only when a new photo was chosen; otherwise keep the old URL.
      if (_pickedBytes != null) {
        final ext = _extensionFor(_pickedMime);
        final ref = FirebaseStorage.instance.ref('users/${user.uid}/avatar.$ext');
        final task = await ref.putData(
          _pickedBytes!,
          SettableMetadata(
            contentType: _pickedMime,
            cacheControl: 'public,max-age=3600',
          ),
        );
        photoUrl = await task.ref.getDownloadURL();
      }

      await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .set({
        'uid': user.uid,
        'fullName': name,
        'name': name, // legacy display alias
        'phone': phone,
        'department': department,
        if (photoUrl != null && photoUrl.isNotEmpty) 'photoUrl': photoUrl,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

      // Keep Firebase Auth metadata in sync, but don't fail the save if the
      // optional Auth write is rejected.
      try {
        await user.updateDisplayName(name);
        if (photoUrl != null && photoUrl.isNotEmpty) {
          await user.updatePhotoURL(photoUrl);
        }
      } catch (_) {}

      profileRevision.value++;

      if (!mounted) return;
      Navigator.pop(
        context,
        ProfileEditResult(
          fullName: name,
          photoUrl: photoUrl,
          phone: phone,
          department: department,
          roleLabel: _roleCtrl.text,
        ),
      );
    } on FirebaseException catch (e) {
      if (!mounted) return;
      final message = _firebaseErrorMessage(e);
      setState(() {
        _saving = false;
        _errorText = message;
      });
      _showSnack(message);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _errorText = 'Could not save your profile: $e';
      });
      _showSnack('Could not save your profile. Please try again.');
    }
  }

  String _firebaseErrorMessage(FirebaseException e) {
    switch (e.code) {
      case 'storage/unauthorized':
      case 'permission-denied':
        return 'Upload permission denied. Ask an administrator to allow '
            'profile photo uploads for your account.';
      case 'storage/canceled':
        return 'The upload was cancelled. Please try again.';
      case 'storage/quota-exceeded':
        return 'Storage quota exceeded. Contact an administrator.';
      case 'storage/retry-limit-exceeded':
      case 'network-request-failed':
        return 'Network error while uploading the photo. Check your '
            'connection and try again.';
      case 'storage/invalid-format':
        return 'That image format is not supported. Choose a JPG or PNG.';
      default:
        return 'Could not save your profile: ${e.message ?? e.code}';
    }
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }

  Widget _preview() {
    final bytes = _pickedBytes;
    Widget image;
    if (bytes != null) {
      image = Image.memory(
        bytes,
        width: 104,
        height: 104,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => _previewFallback(),
      );
    } else if ((_photoUrl ?? '').trim().isNotEmpty) {
      image = Image.network(
        _photoUrl!.trim(),
        width: 104,
        height: 104,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => _previewFallback(),
      );
    } else {
      image = _previewFallback();
    }

    return Container(
      width: 104,
      height: 104,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: AppPalette.border, width: 2),
      ),
      clipBehavior: Clip.antiAlias,
      child: image,
    );
  }

  Widget _previewFallback() {
    final initials = profileInitials(_nameCtrl.text);
    return Container(
      color: AppPalette.inputFill,
      alignment: Alignment.center,
      child: initials.isEmpty
          ? const Icon(Icons.person_rounded,
              size: 46, color: AppPalette.textMuted)
          : Text(
              initials,
              style: const TextStyle(
                fontSize: 30,
                fontWeight: FontWeight.w800,
                color: AppPalette.primary,
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasPhoto = _pickedBytes != null || (_photoUrl ?? '').isNotEmpty;
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: [
            Icon(Icons.manage_accounts_rounded,
                color: AppPalette.primary, size: 26),
            SizedBox(width: 10),
            Expanded(
              child: Text('Profile Edit', textAlign: TextAlign.center),
            ),
          ],
        ),
        content: SizedBox(
          width: AppPalette.dialogWidth(context),
          child: _loading
              ? const Padding(
                  padding: EdgeInsets.symmetric(vertical: 36),
                  child: Center(child: CircularProgressIndicator()),
                )
              : SingleChildScrollView(
                  child: Form(
                    key: _formKey,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(child: _preview()),
                        const SizedBox(height: 10),
                        Center(
                          child: TextButton.icon(
                            onPressed: _saving ? null : _pickPhoto,
                            icon: const Icon(Icons.photo_camera_outlined,
                                size: 18),
                            label: Text(hasPhoto ? 'Change Photo' : 'Choose Photo'),
                          ),
                        ),
                        const Text(
                          'JPG or PNG, up to a few MB. The new photo is shown '
                          'immediately and saved when you tap Save Changes.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: AppPalette.textMuted,
                            height: 1.4,
                          ),
                        ),
                        const SizedBox(height: 18),
                        TextFormField(
                          controller: _nameCtrl,
                          textCapitalization: TextCapitalization.words,
                          decoration: appInputDecoration(
                            label: 'Full Name',
                            icon: Icons.person_outline,
                          ),
                          validator: (value) {
                            if (value == null || value.trim().isEmpty) {
                              return 'Please enter your full name';
                            }
                            if (value.trim().length < 2) {
                              return 'Name is too short';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _roleCtrl,
                          enabled: false,
                          decoration: appInputDecoration(
                            label: 'Role / Title',
                            icon: Icons.badge_outlined,
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _phoneCtrl,
                          keyboardType: TextInputType.phone,
                          decoration: appInputDecoration(
                            label: 'Phone Number',
                            hint: 'e.g. 0911 234 567',
                            icon: Icons.phone_outlined,
                          ),
                          validator: (value) {
                            final phone = (value ?? '').trim();
                            if (phone.isEmpty) return null;
                            if (phone.replaceAll(RegExp(r'[^0-9]'), '').length <
                                9) {
                              return 'Enter a valid phone number';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _departmentCtrl,
                          textCapitalization: TextCapitalization.words,
                          decoration: appInputDecoration(
                            label: 'Department / Office',
                            icon: Icons.account_tree_outlined,
                          ),
                        ),
                        if (_errorText != null) ...[
                          const SizedBox(height: 16),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFEF2F2),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                  color: const Color(0xFFFEE2E2)),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Icon(Icons.error_outline,
                                    size: 18, color: Color(0xFFDC2626)),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    _errorText!,
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      color: Color(0xFF991B1B),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
        ),
        actions: [
          TextButton(
            onPressed:
                _saving ? null : () => Navigator.pop(context),
            child: const Text('Cancel',
                style: TextStyle(color: AppPalette.textMuted)),
          ),
          GradientButton(
            label: _saving ? 'Saving…' : 'Save Changes',
            icon: _saving ? null : Icons.check_rounded,
            width: 180,
            height: 44,
            fontSize: 13,
            onPressed: (_saving || _loading) ? null : _save,
          ),
        ],
      ),
    );
  }
}
