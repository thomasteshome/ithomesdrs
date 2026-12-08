import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:intl/intl.dart';

import 'location_audit.dart';
import 'widgets/user_account_menu.dart';

class TechSubmissionForm extends StatefulWidget {
  const TechSubmissionForm({super.key});

  @override
  State<TechSubmissionForm> createState() => _TechSubmissionFormState();
}

class _TechSubmissionFormState extends State<TechSubmissionForm> {
  final _formKey = GlobalKey<FormState>();
  final Color primaryBlue = const Color(0xFF0D47A1);
  final Color accentGold = const Color(0xFFFFB300);

  // Controllers for Enterprise Info
  final TextEditingController _enterpriseController = TextEditingController();
  final TextEditingController _woredaController = TextEditingController();

  // Controllers for Technology Info
  final TextEditingController _techNameController = TextEditingController();
  final TextEditingController _techScopeController = TextEditingController();
  final TextEditingController _techDescController = TextEditingController();

  bool _isSubmitting = false;

  Future<void> _submitTechReport() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isSubmitting = true);

    try {
      final user = FirebaseAuth.instance.currentUser;
      // Fetching the expert's department to tag the report automatically
      final userDoc = await FirebaseFirestore.instance.collection('users').doc(user!.uid).get();
      final department = userDoc.data()?['assignedCategory'] ?? 'General';

      // Capture the visit location so reviewers can verify it was on-site.
      final enterprise = await lookupEnterpriseCoordinates(
          _enterpriseController.text.trim());
      final location = await captureSubmissionLocation(
        enterpriseLat: enterprise?.lat,
        enterpriseLng: enterprise?.lng,
      );

      await FirebaseFirestore.instance.collection('visits').add({
        'expertEmail': user.email,
        'expertUid': user.uid,
        'industryCategory': department,
        'enterpriseName': _enterpriseController.text.trim(),
        'woreda': _woredaController.text.trim(),
        
        // Specific Technology Fields
        'technologyName': _techNameController.text.trim(),
        'technologyScope': _techScopeController.text.trim(),
        'technologyDescription': _techDescController.text.trim(),
        
        'isTechnologyProject': true, // Flag to differentiate from basic support
        'visitDate': DateFormat('yyyy-MM-dd').format(DateTime.now()),
        'createdAt': FieldValue.serverTimestamp(),
        ...location.toFirestore(),
      });

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(location.hasCoordinates
              ? "Technology Report Submitted Successfully (${location.status})!"
              : "Technology Report Submitted Successfully! Location could not be captured."),
        ),
      );
      Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Submission Error: $e")),
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("New Technology Transfer", style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
        backgroundColor: primaryBlue,
        iconTheme: const IconThemeData(color: Colors.white),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 14),
            child: UserAccountMenuButton(
              radius: 16,
              backgroundColor: Colors.white,
              foregroundColor: primaryBlue,
            ),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _sectionHeader(Icons.business, "Enterprise Details"),
              const SizedBox(height: 15),
              _buildTextField(_enterpriseController, "Enterprise Name", "Enter company name"),
              const SizedBox(height: 15),
              _buildTextField(_woredaController, "Woreda / Location", "e.g. Woreda 03"),
              
              const SizedBox(height: 30),
              _sectionHeader(Icons.precision_manufacturing, "Technology Specifications"),
              const SizedBox(height: 15),
              _buildTextField(_techNameController, "Technology Name", "e.g. Solar Irrigation Pump"),
              const SizedBox(height: 15),
              _buildTextField(_techScopeController, "Technology Scope", "e.g. Prototype Development / Training"),
              const SizedBox(height: 15),
              _buildTextField(
                _techDescController, 
                "Full Description", 
                "Detail the technical specs and transfer process...", 
                maxLines: 4
              ),

              const SizedBox(height: 30),
              Row(
                children: [
                  Icon(Icons.my_location_rounded,
                      size: 16, color: primaryBlue),
                  const SizedBox(width: 6),
                  const Expanded(
                    child: Text(
                      'Your GPS location is attached on submit to verify the visit.',
                      style: TextStyle(fontSize: 12, color: Colors.black54),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                height: 55,
                child: ElevatedButton(
                  onPressed: _isSubmitting ? null : _submitTechReport,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: primaryBlue,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  child: _isSubmitting 
                    ? const CircularProgressIndicator(color: Colors.white)
                    : const Text("SUBMIT TECHNOLOGY REPORT", style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionHeader(IconData icon, String title) {
    return Row(
      children: [
        Icon(icon, color: accentGold, size: 28),
        const SizedBox(width: 10),
        Text(title, style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: primaryBlue)),
      ],
    );
  }

  Widget _buildTextField(TextEditingController controller, String label, String hint, {int maxLines = 1}) {
    return TextFormField(
      controller: controller,
      maxLines: maxLines,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        filled: true,
        fillColor: Colors.grey[100],
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: accentGold, width: 2)),
      ),
      validator: (value) => value == null || value.isEmpty ? "This field is required" : null,
    );
  }
}