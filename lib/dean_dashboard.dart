import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:intl/intl.dart';
import 'package:excel/excel.dart' as ex; 
import 'package:file_saver/file_saver.dart';
import 'widgets/dean_sidebar.dart';
import 'widgets/app_ui.dart';
import 'widgets/notification_bell.dart';
import 'widgets/support_year_registry.dart';
import 'enterprise_reports.dart';
import 'notification_service.dart';
import 'validators.dart';
import 'firestore_safe.dart';
import 'change_password.dart';
import 'profile_edit.dart';
import 'widgets/user_account_menu.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:syncfusion_flutter_charts/charts.dart';

/// Departments managed at GIC — used by the Dean's user-creation and
/// broadcast-targeting forms.
const List<String> _collegeDepartments = [
  'Construction', 'ICT', 'Electrical', 'Mechanical',
  'Textile', 'Automotive', 'Manufacturing', 'Civil Engineering', 'Other',
];

/// The 12 Amharic enterprise sectors used by the Add/Edit Enterprise forms.
/// Kept as a single source of truth so dropdowns stay consistent.
const List<String> _enterpriseSectors = [
  'ከ/ግብርና',
  'ኮብል ንጣፍ',
  'እንጨት',
  'ልብስ ስፌት',
  'ዳቦ እና ኬክ',
  'እንጨት እና ብረታ ብረት',
  'ንግድ',
  'አገልግሎት',
  'ዳቦ ሽያጭ',
  'ኮንስትራክሽን',
  'ብሎኬት ማምረት',
  'ደ/ም/ዝ',
];

/// Returns [value] if it is a valid (trimmed) member of [_enterpriseSectors],
/// otherwise null — so legacy English values never reach a DropdownButton.
String? _safeEnterpriseSector(String? raw) {
  final v = (raw ?? '').trim();
  if (v.isEmpty) return null;
  return _enterpriseSectors.contains(v) ? v : null;
}

/// Dean review states for a submitted field support report.
const List<String> _reportReviewStatuses = [
  'Pending Review',
  'Reviewed',
  'Needs Follow-up',
  'Completed',
];

/// Reports without a recorded review status are awaiting the Dean's review.
String _reportReviewStatusOf(Map<String, dynamic> data) {
  final raw = (data['reviewStatus'] ?? '').toString().trim();
  return _reportReviewStatuses.contains(raw) ? raw : 'Pending Review';
}

Widget _reportStatusBadge(String status) {
  final Color color = status == 'Reviewed'
      ? const Color(0xFF2563EB)
      : status == 'Needs Follow-up'
          ? const Color(0xFFEA580C)
          : status == 'Completed'
              ? const Color(0xFF16A34A)
              : const Color(0xFFD97706);
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.10),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: color.withValues(alpha: 0.45)),
    ),
    child: Text(
      status,
      style: TextStyle(
          color: color, fontSize: 11.5, fontWeight: FontWeight.w700),
    ),
  );
}

DateTime? _reportDateValue(Map<String, dynamic> data) {
  for (final key in const ['reportDate', 'completedAt', 'timestamp']) {
    final raw = data[key];
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    if (raw != null) {
      final parsed = DateTime.tryParse(raw.toString());
      if (parsed != null) return parsed;
    }
  }
  return null;
}

String _reportDateLabel(Map<String, dynamic> data) {
  final dt = _reportDateValue(data);
  return dt == null ? 'No Date' : DateFormat('dd MMM yyyy').format(dt);
}

String _reportExpertLabel(Map<String, dynamic> data) {
  for (final key in const [
    'expertName',
    'submittedBy',
    'expertEmail',
    'submittedByEmail',
  ]) {
    final value = (data[key] ?? '').toString().trim();
    if (value.isNotEmpty) return value;
  }
  return 'Unknown expert';
}

String _reportLocation(Map<String, dynamic> data) {
  final lat = (data['lat'] ?? data['latitude'] ?? '').toString().trim();
  final lng = (data['lng'] ?? data['longitude'] ?? '').toString().trim();
  if (lat.isNotEmpty && lng.isNotEmpty) return '$lat, $lng';
  final location =
      (data['location'] ?? data['visitLocation'] ?? '').toString().trim();
  return location.isEmpty ? 'Not recorded' : location;
}

/// Visit window recorded on the plan (if any), formatted for display.
String _reportVisitPeriod(Map<String, dynamic> data) {
  final start = (data['startDate'] ?? '').toString().trim().isEmpty
      ? null
      : data['startDate'];
  final end = (data['endDate'] ?? '').toString().trim().isEmpty
      ? null
      : data['endDate'];
  if (start == null && end == null) return 'Not recorded';
  return '${gicFormatDate(start)} → ${gicFormatDate(end)}';
}

/// One-line preview for the report card (first filled template section or the
/// report summary).
String _reportSummaryPreview(Map<String, dynamic> data) {
  final sections = data['templateSections'];
  if (sections is Map && sections.isNotEmpty) {
    for (final entry in sections.entries) {
      final text = (entry.value ?? '').toString().trim();
      if (text.isNotEmpty) return text;
    }
  }
  final finalReport = (data['finalReport'] ?? '').toString().trim();
  if (finalReport.isNotEmpty) return finalReport;
  return (data['tasksPerformed'] ?? '').toString().trim();
}

/// Full report notes: structured template sections when present, otherwise the
/// legacy summary / tasks / challenges / solutions fields.
String _reportNotesText(Map<String, dynamic> data) {
  final sections = data['templateSections'];
  if (sections is Map && sections.isNotEmpty) {
    final lines = <String>[];
    for (final entry in sections.entries) {
      final text = (entry.value ?? '').toString().trim();
      if (text.isNotEmpty) lines.add('${entry.key}: $text');
    }
    if (lines.isNotEmpty) return lines.join('\n');
  }
  final parts = <String>[];
  void add(String label, String key) {
    final value = (data[key] ?? '').toString().trim();
    if (value.isNotEmpty) parts.add('$label: $value');
  }

  add('Summary', 'finalReport');
  add('Tasks performed', 'tasksPerformed');
  add('Challenges', 'challenges');
  add('Solutions provided', 'solutionsProvided');
  return parts.join('\n');
}

// ============================ STAFF HELPERS ============================
// Directory records are legacy-friendly: names, departments, phone numbers
// and activity timestamps may all be missing, so every reader has a fallback.

String _staffEmailOf(Map<String, dynamic> data) =>
    (data['email'] ?? '').toString().trim();

/// True when the document carries a usable display name (not blank and not
/// the legacy "Unknown Expert" placeholder).
bool _staffHasRealName(Map<String, dynamic> data) {
  final name = (data['name'] ?? '').toString().trim();
  return name.isNotEmpty && name.toLowerCase() != 'unknown expert';
}

/// Display name with a clean fallback: prettified email username, then
/// "Staff Member". Never shows "Unknown Expert".
String _staffDisplayName(Map<String, dynamic> data) {
  if (_staffHasRealName(data)) return (data['name'] ?? '').toString().trim();
  final email = _staffEmailOf(data);
  if (email.isNotEmpty) {
    final prefix = email.split('@').first;
    final words = prefix
        .replaceAll(RegExp(r'[._\-]+'), ' ')
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty);
    final pretty = words
        .map((w) => w[0].toUpperCase() + w.substring(1).toLowerCase())
        .join(' ');
    if (pretty.isNotEmpty) return pretty;
  }
  return 'Staff Member';
}

String _staffRoleLabel(Map<String, dynamic> data) {
  final role = (data['role'] ?? '').toString().trim();
  if (role == 'dean' || role == 'Dean') return 'Dean';
  if (role == 'deptHead' || role == 'Department Head') return 'Dept Head';
  return 'Expert';
}

String _staffDepartmentOf(Map<String, dynamic> data) {
  final dept = (data['department'] ?? '').toString().trim();
  if (dept.isEmpty ||
      dept.toLowerCase() == 'null' ||
      dept.toLowerCase() == 'none') {
    return 'General';
  }
  return dept;
}

String _staffPhoneOf(Map<String, dynamic> data) {
  for (final key in const [
    'phone',
    'phoneNumber',
    'mobile',
    'telephone',
  ]) {
    final value = (data[key] ?? '').toString().trim();
    if (value.isNotEmpty) return value;
  }
  return '';
}

String _staffStatusLabel(Map<String, dynamic> data) {
  final raw = (data['status'] ?? data['accountStatus'] ?? '').toString().trim();
  if (raw.isNotEmpty) return raw;
  return data['isActive'] == true ? 'Active' : '';
}

DateTime? _staffTimeValue(dynamic raw) {
  if (raw == null) return null;
  if (raw is Timestamp) return raw.toDate();
  if (raw is DateTime) return raw;
  final text = raw.toString().trim();
  return text.isEmpty ? null : DateTime.tryParse(text);
}

DateTime? _staffFirstTime(Map<String, dynamic> data, List<String> keys) {
  for (final key in keys) {
    final value = _staffTimeValue(data[key]);
    if (value != null) return value;
  }
  return null;
}

String _staffLastActiveLabel(Map<String, dynamic> data) {
  final dt = _staffFirstTime(
      data, const ['lastActive', 'lastLogin', 'lastSeen', 'updatedAt']);
  return dt == null ? '' : DateFormat('dd MMM yyyy · HH:mm').format(dt);
}

const List<String> _staffCheckInKeys = [
  'checkInAt',
  'checkedInAt',
  'startedAt',
  'checkInTime',
  'visitStartedAt',
];

String _staffCheckInLabel(Map<String, dynamic> data) {
  final dt = _staffFirstTime(data, _staffCheckInKeys);
  return dt == null ? '' : DateFormat('dd MMM yyyy · HH:mm').format(dt);
}

String _staffDurationLabel(Map<String, dynamic> data) {
  final dt = _staffFirstTime(data, _staffCheckInKeys);
  if (dt == null) return '';
  final diff = DateTime.now().difference(dt);
  if (diff.isNegative) return '';
  if (diff.inMinutes < 1) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m';
  final hours = diff.inHours;
  final minutes = diff.inMinutes.remainder(60);
  return minutes == 0 ? '${hours}h' : '${hours}h ${minutes}m';
}

/// "alemi" / "gofa zuria" -> "Alemi" / "Gofa Zuria"; acronyms are preserved.
String _staffTitleCase(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return '';
  return text.split(RegExp(r'\s+')).map((word) {
    if (word.isEmpty) return word;
    if (word != word.toLowerCase()) return word;
    return word[0].toUpperCase() + word.substring(1);
  }).join(' ');
}

String _staffInitials(String name) {
  final words = name
      .trim()
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .toList();
  if (words.isEmpty) return '?';
  if (words.length == 1) return words.first[0].toUpperCase();
  return (words[0][0] + words[1][0]).toUpperCase();
}

String _planEnterpriseName(Map<String, dynamic> data) {
  final name =
      (data['targetEnterprise'] ?? data['enterpriseName'] ?? '').toString().trim();
  return name;
}

/// A plan belongs to a staff member when its recorded expert name/email (or
/// expert id) matches the directory record.
bool _planBelongsToStaff(
    QueryDocumentSnapshot plan, QueryDocumentSnapshot user) {
  final planData = plan.data() as Map<String, dynamic>? ?? const {};
  final userData = user.data() as Map<String, dynamic>? ?? const {};
  final planExpertId =
      (planData['expertId'] ?? planData['userId'] ?? '').toString().trim();
  if (planExpertId.isNotEmpty && planExpertId == user.id) return true;
  final planKeys = <String>{
    for (final key in const [
      'expertName',
      'submittedBy',
      'expertEmail',
      'submittedByEmail',
    ])
      (planData[key] ?? '').toString().trim().toLowerCase(),
  }..remove('');
  final userKeys = <String>{
    (userData['name'] ?? '').toString().trim().toLowerCase(),
    (userData['email'] ?? '').toString().trim().toLowerCase(),
  }..remove('');
  return planKeys.any(userKeys.contains);
}

List<QueryDocumentSnapshot> _staffAssignedPlans(
    QueryDocumentSnapshot user, List<QueryDocumentSnapshot> plans) {
  final assigned =
      plans.where((plan) => _planBelongsToStaff(plan, user)).toList();
  assigned.sort((a, b) {
    final aDate = _reportDateValue(a.data() as Map<String, dynamic>? ?? const {}) ??
        DateTime.fromMillisecondsSinceEpoch(0);
    final bDate = _reportDateValue(b.data() as Map<String, dynamic>? ?? const {}) ??
        DateTime.fromMillisecondsSinceEpoch(0);
    return bDate.compareTo(aDate);
  });
  return assigned;
}

QueryDocumentSnapshot? _staffForPlan(
    List<QueryDocumentSnapshot> users, QueryDocumentSnapshot plan) {
  for (final user in users) {
    if (_planBelongsToStaff(plan, user)) return user;
  }
  return null;
}

/// Clickable task counter on a staff card with an explicit hover state.
class _StaffTasksButton extends StatefulWidget {
  final int count;
  final VoidCallback onTap;

  const _StaffTasksButton({required this.count, required this.onTap});

  @override
  State<_StaffTasksButton> createState() => _StaffTasksButtonState();
}

class _StaffTasksButtonState extends State<_StaffTasksButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    const base = AppPalette.primary;
    return Tooltip(
      message: widget.count == 0
          ? "No tasks assigned yet — click to assign"
          : "View ${widget.count} assigned task${widget.count == 1 ? '' : 's'}",
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: base.withValues(alpha: _hovered ? 0.14 : 0.07),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: base.withValues(alpha: _hovered ? 0.45 : 0.18),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.assignment_outlined,
                    size: 15, color: base),
                const SizedBox(width: 5),
                Text(
                  "${widget.count}",
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: base,
                  ),
                ),
                const SizedBox(width: 3),
                const Text(
                  "Tasks",
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: base,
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

class DeanDashboard extends StatefulWidget {
  const DeanDashboard({super.key});

  @override
  State<DeanDashboard> createState() => _DeanDashboardState();
}

class _DeanDashboardState extends State<DeanDashboard> {
  int _currentIndex = 0;
  double? selectedLat;
  double? selectedLng;
  final _formKey = GlobalKey<FormState>();
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = ""; // To store the current search text
  final TextEditingController _woredaController = TextEditingController();
  String _planStatusFilter = 'Pending Dean Review'; // Filter for the Dean's Plan Review tab
  String _scheduleDeptFilter = 'All'; // Filters for the read-only Schedule Overview
  String _scheduleExpertFilter = 'All';

  // --- Enterprise registry: support-year tracking (Dean Portal) ---
  // The active bottom year tab. Enterprises are grouped by the Ethiopian
  // (ዓ.ም) year they started receiving support.
  String _selectedSupportYear = gicCurrentSupportYear().toString();
  String _deptFilter = 'All';
  final Set<String> _customSupportYears = <String>{};
  final Set<String> _deletedSupportYears = <String>{};

  // --- Year-scoped sector / category tabs (Enterprise Registry) ---
  // Each specific support year is browsed one enterprise category at a time
  // (Construction, Trade, plus any categories added on that year's tab bar).
  static const List<String> _defaultSectorTabs = ['Construction', 'Trade'];
  static const List<int> _registryPageSizeOptions = [10, 15, 25];
  int _registryPageSize = 15;
  String _sectorTab = _defaultSectorTabs.first;
  int _registryPage = 0;
  final Map<String, Set<String>> _customSectorTabs = <String, Set<String>>{};

  // --- Field support reports (Dean review queue) ---
  // A single stable stream so typing in the search box does not resubscribe.
  late final Stream<QuerySnapshot> _supportReportsStream =
      FirebaseFirestore.instance
          .collection('expert_plans')
          .where('status', isEqualTo: 'Completed')
          .orderBy('reportDate', descending: true)
          .snapshots();
  final TextEditingController _reportSearchController =
      TextEditingController();
  String _reportSearch = '';
  String _reportYear = allSupportYears;
  String _reportFormat = 'All Formats';
  String _reportStatus = 'All Statuses';
  // Reports keep their own year tabs (add / rename / delete) because the tabs
  // are derived from report dates rather than the enterprise registry.
  final Set<String> _reportCustomYears = <String>{};
  final Set<String> _reportDeletedYears = <String>{};

  // --- System Overview year filter ---
  // Filters every metric and chart on the Home tab. Defaults to all years and
  // is populated with whichever support years the loaded records carry.
  String _overviewYear = allSupportYears;

  // --- Staff & Field Operations ---
  // Stable streams: searching/filtering the directory must not resubscribe.
  // Every registered account belongs in the staff directory. Filtering by a
  // fixed list of role strings silently hid accounts whose role was stored
  // differently (or not at all), so the directory reads the whole collection
  // and normalises the role label for display instead.
  late final Stream<QuerySnapshot> _staffUsersStream =
      FirebaseFirestore.instance.collection('users').snapshots();
  late final Stream<QuerySnapshot> _staffPlansStream =
      FirebaseFirestore.instance.collection('expert_plans').snapshots();
  final TextEditingController _staffSearchController =
      TextEditingController();
  String _staffSearch = '';
  String _staffRoleFilter = 'All Roles';
  String _staffDeptFilter = 'All Departments';

  @override
  void initState() {
    super.initState();
    _selectedSupportYear = gicCurrentSupportYear().toString();
    _loadSupportYearConfig();
    _loadReportYearConfig();
    _loadSectorTabConfig();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _woredaController.dispose();
    _reportSearchController.dispose();
    _staffSearchController.dispose();
    super.dispose();
  }
  // --- 1. EXPORT TO EXCEL LOGIC ---
  // Exports only the records of the active support-year tab (and the active
  // department filter, when one is selected).
  Future<void> _exportToExcel({String? supportYear}) async {
    var excel = ex.Excel.createExcel();
    ex.Sheet sheetObject = excel['Enterprise_Report'];
    excel.delete('Sheet1');

    final String yearFilter = supportYear ?? _selectedSupportYear;

    List<ex.CellValue> headers = [
      ex.TextCellValue("LMIS #"), ex.TextCellValue("Enterprise Name"),
      ex.TextCellValue("Representative"), ex.TextCellValue("Phone"),
      ex.TextCellValue("Sector"), ex.TextCellValue("Sub-Sector"),
      ex.TextCellValue("Woreda"), ex.TextCellValue("Male"),
      ex.TextCellValue("Female"), ex.TextCellValue("Total"),
      ex.TextCellValue("Owning Department"), ex.TextCellValue("Support Year"),
      ex.TextCellValue("Progression Status"), ex.TextCellValue("Location"),
      ex.TextCellValue("Support Provided"), ex.TextCellValue("Current Capital"),
      ex.TextCellValue("Last Follow-Up"), ex.TextCellValue("Follow-Up Remarks"),
    ];
    sheetObject.appendRow(headers);

    QuerySnapshot snapshot = await FirebaseFirestore.instance.collection('enterprises').get();

    final docs = snapshot.docs.where((doc) {
      final data = doc.data() as Map<String, dynamic>? ?? const <String, dynamic>{};
      if (yearFilter != allSupportYears &&
          gicNormalizeYear(data['supportYear']) != yearFilter) {
        return false;
      }
      return _deptFilter == 'All' ||
          (data['department'] ?? '').toString() == _deptFilter;
    });

    for (var doc in docs) {
      final data = doc.data() as Map<String, dynamic>? ?? const <String, dynamic>{};
      sheetObject.appendRow([
        ex.TextCellValue(data['lmis'] ?? ""),
        ex.TextCellValue(data['entName'] ?? ""),
        ex.TextCellValue(data['repName'] ?? ""),
        ex.TextCellValue(data['phone'] ?? ""),
        ex.TextCellValue(data['sector'] ?? ""),
        ex.TextCellValue(data['subSector'] ?? ""),
        ex.TextCellValue(data['woreda'] ?? ""),
        ex.IntCellValue(data['maleCount'] ?? 0),
        ex.IntCellValue(data['femaleCount'] ?? 0),
        ex.IntCellValue(data['totalCount'] ?? 0),
        ex.TextCellValue(data['department'] ?? ""),
        ex.TextCellValue(gicNormalizeYear(data['supportYear'])),
        ex.TextCellValue(gicProgressionOf(data)),
        ex.TextCellValue(
            "${data['lat'] ?? ''}, ${data['lng'] ?? ''}"),
        ex.TextCellValue(gicSupportTags(data).join(', ')),
        ex.TextCellValue(formatInitialCapital(data['currentCapital'])),
        ex.TextCellValue(gicFormatDate(data['lastFollowUp'])),
        ex.TextCellValue((data['followUpRemarks'] ?? '').toString()),
      ]);
    }

    var fileBytes = excel.save();
    if (fileBytes != null) {
      await FileSaver.instance.saveFile(
        name: yearFilter == allSupportYears
            ? "GIC_Enterprise_Registry"
            : "GIC_Enterprise_Registry_$yearFilter",
        bytes: Uint8List.fromList(fileBytes),
        ext: "xlsx",
        mimeType: MimeType.microsoftExcel,
      );
    }
  }

  // --- 2. DETAIL DIALOG (SHOW ALL INFO) ---
  void _showEnterpriseDetails(Map<String, dynamic> data) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(data['entName'] ?? "Enterprise Details"),
        content: SizedBox(
          width: AppPalette.dialogWidth(context, max: 400),
          child: SingleChildScrollView(
            child: Column(
              children: [
                _detailRow("LMIS Number", data['lmis']),
                _detailRow("Representative", data['repName']),
                _detailRow("Phone", data['phone']),
                const Divider(),
                _detailRow("Main Sector", data['sector']),
                _detailRow("Sub Sector", data['subSector']),
                _detailRow("Woreda", data['woreda']),
                const Divider(),
                _detailRow("Male Count", data['maleCount']?.toString()),
                _detailRow("Female Count", data['femaleCount']?.toString()),
                _detailRow("Total Operators", data['totalCount']?.toString(), isBold: true),
                const Divider(),
                _detailRow("Initial Capital", formatInitialCapital(data['initialCapital']), isBold: true),
                const Divider(),
                _detailRow("Owning Department", (data['department'] ?? 'N/A').toString()),
                _detailRow("Support Year", gicNormalizeYear(data['supportYear']).isEmpty ? 'N/A' : '${gicNormalizeYear(data['supportYear'])} ዓ.ም'),
                _detailRow("Progression Status", gicProgressionOf(data), isBold: true),
                _detailRow("Model Enterprise", (data['isModel'] == true) ? 'Yes' : 'No'),
                if (gicSupportTags(data).isNotEmpty)
                  _detailRow("Support Provided", gicSupportTags(data).join(', ')),
                _detailRow("Current Capital", formatInitialCapital(data['currentCapital'])),
                _detailRow("Last Follow-Up", gicFormatDate(data['lastFollowUp'])),
                if ((data['followUpRemarks'] ?? '').toString().isNotEmpty)
                  _detailRow("Follow-Up Remarks", data['followUpRemarks'].toString()),
                if (gicAuditHistory(data).isNotEmpty) ...[
                  const Divider(),
                  _detailRow("Audit Trail", '${gicAuditHistory(data).length} change(s)', isBold: true),
                  for (final entry in gicAuditHistory(data).reversed.take(3))
                    _detailRow(
                      (entry['field'] ?? 'update').toString(),
                      '${entry['from'] ?? '—'} → ${entry['to'] ?? '—'} · '
                      '${entry['by'] ?? 'unknown'} · ${gicFormatDate(entry['at'])}',
                    ),
                ],
              ],
            ),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text("Close"))],
      ),
    );
  }

  Widget _detailRow(String label, String? value, {bool isBold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(color: Colors.blueGrey)),
          Text(value ?? "N/A", style: TextStyle(fontWeight: isBold ? FontWeight.bold : FontWeight.normal)),
        ],
      ),
    );
  }

  /// Circular, color-tinted action button used in the registry's Actions
  /// column (View / Edit / Delete). Matches the pastel chip aesthetic.
  Widget _actionIcon(IconData icon, String tooltip, Color color, VoidCallback onTap) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(7),
            child: Icon(icon, size: 19, color: color),
          ),
        ),
      ),
    );
  }

  // --- 3. REGISTRATION FORM ---
  void _showAddEnterpriseForm() {
  final nameController = TextEditingController();
  final lmisController = TextEditingController();
  final sectorController = TextEditingController();
  final subSectorController = TextEditingController();
  final repNameController = TextEditingController();
  final phoneController = TextEditingController();
  final maleCountController = TextEditingController(text: '0');
  final femaleCountController = TextEditingController(text: '0');
  final initialCapitalController = TextEditingController();
  final woredaController = TextEditingController();
  String? entDepartment;
  // Support-year tracking fields default to the active bottom year tab.
  final supportYearController = TextEditingController(
    text: _selectedSupportYear == allSupportYears
        ? gicCurrentSupportYear().toString()
        : _selectedSupportYear,
  );
  String progressionStatus = gicActiveProgression;
  final currentCapitalController = TextEditingController();
  final remarksController = TextEditingController();
  final Set<String> supportProvided = <String>{};
  DateTime? lastFollowUp;

  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(25))),
    builder: (context) => StatefulBuilder( // Added to update the "Location Set" text
      builder: (context, setSheetState) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom,
          left: AppPalette.isMobile(context) ? 14 : 30,
          right: AppPalette.isMobile(context) ? 14 : 30,
          top: AppPalette.isMobile(context) ? 18 : 30,
        ),
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text("Official Registration", style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: Color(0xFF0D47A1))),
                const SizedBox(height: 20),
                _pairFields(
                  _buildField(lmisController, "LMIS #", Icons.tag),
                  _buildField(nameController, "Enterprise Name", Icons.business),
                ),
                const SizedBox(height: 10),
                _buildField(repNameController, "Representative", Icons.person),
                _buildField(phoneController, "Phone", Icons.phone, isPhone: true),
                _pairFields(
                  _buildField(sectorController, "Sector", Icons.category),
                  _buildField(subSectorController, "Sub Sector", Icons.account_tree),
                ),
                _pairFields(
                  _buildField(initialCapitalController, "Initial Capital (ETB)", Icons.payments_outlined, isNumber: true),
                  _buildField(woredaController, "Woreda", Icons.map),
                ),
                _pairFields(
                  _buildField(maleCountController, "Male", Icons.male, isNumber: true),
                  _buildField(femaleCountController, "Female", Icons.female, isNumber: true),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: entDepartment,
                  decoration: const InputDecoration(
                    labelText: "Owning Department",
                    hintText: "Select owning department",
                    prefixIcon: Icon(Icons.account_tree_outlined, size: 20),
                  ),
                  items: [
                    for (final s in _enterpriseSectors)
                      DropdownMenuItem(value: s, child: Text(s)),
                  ],
                  onChanged: (v) => setSheetState(() => entDepartment = v),
                ),
                const SizedBox(height: 10),
                _pairFields(
                  _buildField(supportYearController, "Support Year (ዓ.ም)", Icons.calendar_month_rounded, isNumber: true),
                  DropdownButtonFormField<String>(
                    initialValue: progressionStatus,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: "Progression Status (ቆይታ)",
                      prefixIcon: Icon(Icons.trending_up_rounded, size: 20),
                    ),
                    items: [
                      for (final s in gicProgressionStatuses)
                        DropdownMenuItem(
                          value: s,
                          child: Text(s, overflow: TextOverflow.ellipsis, style: gicAmharicStyle.copyWith(fontSize: 13)),
                        ),
                    ],
                    onChanged: (v) => setSheetState(
                        () => progressionStatus = v ?? gicActiveProgression),
                  ),
                ),
                const SizedBox(height: 14),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text("Support Provided",
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Colors.blueGrey.shade700)),
                ),
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final option in gicSupportProvidedOptions)
                        FilterChip(
                          label: Text(option, style: const TextStyle(fontSize: 12)),
                          selected: supportProvided.contains(option),
                          onSelected: (sel) => setSheetState(() {
                            if (sel) {
                              supportProvided.add(option);
                            } else {
                              supportProvided.remove(option);
                            }
                          }),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                _buildField(currentCapitalController, "Current Capital / Avg. Monthly Income (ETB) — optional", Icons.trending_up, isNumber: true, isOptional: true),
                const SizedBox(height: 10),
                InkWell(
                  onTap: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: lastFollowUp ?? DateTime.now(),
                      firstDate: DateTime(2015),
                      lastDate: DateTime(DateTime.now().year + 2),
                    );
                    if (picked != null) setSheetState(() => lastFollowUp = picked);
                  },
                  child: InputDecorator(
                    decoration: const InputDecoration(
                      labelText: "Last Follow-Up Date",
                      prefixIcon: Icon(Icons.event_available_outlined, size: 20),
                    ),
                    child: Text(
                      lastFollowUp == null ? 'Select date (optional)' : gicFormatDate(lastFollowUp),
                      style: TextStyle(fontSize: 14, color: lastFollowUp == null ? Colors.blueGrey : Colors.black87),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: remarksController,
                  maxLines: 2,
                  decoration: appInputDecoration(label: "Follow-Up Remarks", icon: Icons.notes_rounded),
                ),

                // --- LOCATION PICKER UI ---
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: ListTile(
                    leading: Icon(Icons.location_on, color: selectedLat == null ? Colors.grey : Colors.green),
                    title: Text(
                      selectedLat == null 
                        ? "Enterprise Location (Required)" 
                        : "Location Captured: ${selectedLat!.toStringAsFixed(4)}, ${selectedLng!.toStringAsFixed(4)}",
                      style: TextStyle(fontSize: 14, color: selectedLat == null ? Colors.red : Colors.black),
                    ),
                    trailing: ElevatedButton(
                      onPressed: () async {
                        LatLng? result = await _showMapPickerDialog(context);
                        if (result != null) {
                          setSheetState(() { // Updates the text inside the bottom sheet
                            selectedLat = result.latitude;
                            selectedLng = result.longitude;
                          });
                        }
                      },
                      child: const Text("Pick on Map"),
                    ),
                  ),
                ),

                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: GradientButton(
                    label: "Save to Database",
                    icon: Icons.save_rounded,
                    height: 50,
                    onPressed: () async {
                      if (!_formKey.currentState!.validate()) return;
                      if (selectedLat == null) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text("Please select a location on the map first!")),
                        );
                        return;
                      }
                      final bool unique = await _confirmEnterpriseUniqueness(
                          lmis: lmisController.text, phone: phoneController.text);
                      if (!unique || !mounted) return;
                      {
                        int m = int.tryParse(maleCountController.text) ?? 0;
                        int f = int.tryParse(femaleCountController.text) ?? 0;
                        final String actor =
                            FirebaseAuth.instance.currentUser?.email ?? 'Unknown user';

                        await FirebaseFirestore.instance.collection('enterprises').add({
                          'lmis': lmisController.text,
                          'entName': nameController.text,
                          'repName': repNameController.text,
                          'phone': phoneController.text,
                          'sector': sectorController.text,
                          'subSector': subSectorController.text,
                          'woreda': woredaController.text,
                          'initialCapital': double.tryParse(initialCapitalController.text.trim()) ?? 0.0,
                          'maleCount': m,
                          'femaleCount': f,
                          'totalCount': m + f,
                          'lat': selectedLat, // Saving the picked Latitude
                          'lng': selectedLng, // Saving the picked Longitude
                          'isModel': progressionStatus == gicModelProgression,
                          'department': entDepartment ?? '', // For department-scoped visibility
                          'supportYear': supportYearController.text.trim(),
                          'progressionStatus': progressionStatus,
                          'supportProvided': supportProvided.toList(),
                          'currentCapital': currentCapitalController.text.trim().isEmpty
                              ? null
                              : double.tryParse(currentCapitalController.text.trim()),
                          'lastFollowUp':
                              lastFollowUp == null ? null : Timestamp.fromDate(lastFollowUp!),
                          'followUpRemarks': remarksController.text.trim(),
                          'createdBy': actor,
                          'updatedBy': actor,
                          'auditHistory': [
                            {
                              'field': 'created',
                              'from': '',
                              'to': progressionStatus,
                              'by': actor,
                              'at': Timestamp.now(),
                            }
                          ],
                          'timestamp': FieldValue.serverTimestamp(),
                        });

                        // Reset variables for the next registration
                        setState(() {
                          selectedLat = null;
                          selectedLng = null;
                        });
                        
                        if (!context.mounted) return;
                        Navigator.pop(context);
                      }
                    },
                  ),
                ),
                const SizedBox(height: 30),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
Future<LatLng?> _showMapPickerDialog(BuildContext context) async {
  LatLng? pickedLocation;
  return showDialog<LatLng>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        title: const Text("Select Enterprise Location"),          content: SizedBox(
            width: AppPalette.dialogWidth(context, max: 520),
            height: (MediaQuery.sizeOf(context).height * 0.5).clamp(280.0, 420.0),
            child: GoogleMap(
            initialCameraPosition: const CameraPosition(
              target: LatLng(8.9599, 38.7115), // Center on Jemo, Addis Ababa
              zoom: 14.5,
            ),
            onTap: (pos) {
              setDialogState(() => pickedLocation = pos);
            },
            markers: pickedLocation == null ? {} : {
              Marker(markerId: const MarkerId("picked"), position: pickedLocation!),
            },
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text("Cancel")),
          ElevatedButton(
            onPressed: pickedLocation == null ? null : () => Navigator.pop(context, pickedLocation),
            child: const Text("Confirm Location"),
          ),
        ],
      ),
    ),
  );
}
  // Side-by-side fields on desktop, stacked single-column on phones.
  Widget _pairFields(Widget first, Widget second, {double gap = 10}) {
    if (MediaQuery.sizeOf(context).width < 600) {
      return Column(
          children: [first, SizedBox(height: gap), second, SizedBox(height: gap)]);
    }
    return Row(children: [
      Expanded(child: first),
      SizedBox(width: gap),
      Expanded(child: second),
    ]);
  }

  Widget _buildField(TextEditingController controller, String label, IconData icon,
      {bool isNumber = false, bool isPhone = false, bool isOptional = false}) {
    return TextFormField(
      controller: controller,
      keyboardType: isNumber
          ? TextInputType.number
          : (isPhone ? TextInputType.phone : TextInputType.text),
      decoration: appInputDecoration(label: label, icon: icon),
      validator: isPhone
          ? phoneField
          : (value) => isOptional ? null : requiredField(value),
    );
  }

  // --- DUPLICATE SAFEGUARDS ---
  // Blocks a reused LMIS # and warns (with an explicit override) when the
  // phone number already belongs to another enterprise.
  Future<bool> _confirmEnterpriseUniqueness({
    required String lmis,
    required String phone,
    String? excludeId,
  }) async {
    final String lmisKey = lmis.trim().toLowerCase();
    final String phoneKey = phone.replaceAll(RegExp(r'[^0-9]'), '');
    String? lmisOwner;
    final List<String> phoneOwners = <String>[];

    try {
      final snapshot =
          await FirebaseFirestore.instance.collection('enterprises').get();
      for (final doc in snapshot.docs) {
        if (excludeId != null && doc.id == excludeId) continue;
        final data = doc.data() as Map<String, dynamic>? ?? const <String, dynamic>{};
        final name = (data['entName'] ?? 'another enterprise').toString();
        final otherLmis = (data['lmis'] ?? '').toString().trim().toLowerCase();
        final otherPhone = (data['phone'] ?? '')
            .toString()
            .replaceAll(RegExp(r'[^0-9]'), '');
        if (lmisKey.isNotEmpty && otherLmis == lmisKey) lmisOwner ??= name;
        if (phoneKey.isNotEmpty && otherPhone == phoneKey) {
          phoneOwners.add(name);
        }
      }
    } catch (_) {
      // Never block registration because the duplicate check itself failed.
      return true;
    }

    if (lmisOwner != null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('LMIS # ${lmis.trim()} is already registered to "$lmisOwner".'),
            behavior: SnackBarBehavior.floating,
            backgroundColor: const Color(0xFFDC2626),
          ),
        );
      }
      return false;
    }

    if (phoneOwners.isNotEmpty && mounted) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: const Text('Duplicate phone number'),
          content: Text(
            'The phone number ${phone.trim()} is already used by:\n\n'
            '${phoneOwners.map((e) => '• $e').join('\n')}\n\n'
            'Continue registering this enterprise anyway?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel', style: TextStyle(color: Colors.blueGrey)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFD97706)),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Save Anyway', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      );
      return proceed == true;
    }
    return true;
  }

  Map<String, dynamic> _auditEntry(String field, String from, String to) {
    return {
      'field': field,
      'from': from,
      'to': to,
      'by': FirebaseAuth.instance.currentUser?.email ?? 'Unknown user',
      'at': Timestamp.now(),
    };
  }

  // --- 3b. EDIT ENTERPRISE (PRE-FILLED MODAL) ---
  void _showEditEnterpriseDialog(DocumentSnapshot doc, Map<String, dynamic> data) {
    final editFormKey = GlobalKey<FormState>();
    final nameController = TextEditingController(text: (data['entName'] ?? '').toString());
    final lmisController = TextEditingController(text: (data['lmis'] ?? '').toString());
    final sectorController = TextEditingController(text: (data['sector'] ?? '').toString());
    final subSectorController = TextEditingController(text: (data['subSector'] ?? '').toString());
    final repNameController = TextEditingController(text: (data['repName'] ?? '').toString());
    final phoneController = TextEditingController(text: (data['phone'] ?? '').toString());
    final maleCountController = TextEditingController(text: (data['maleCount'] ?? 0).toString());
    final femaleCountController = TextEditingController(text: (data['femaleCount'] ?? 0).toString());
    final initialCapitalController = TextEditingController(text: (data['initialCapital'] ?? '').toString());
    final woredaController = TextEditingController(text: (data['woreda'] ?? '').toString());
    final supportYearController = TextEditingController(
      text: gicNormalizeYear(data['supportYear']).isEmpty
          ? (_selectedSupportYear == allSupportYears
              ? gicCurrentSupportYear().toString()
              : _selectedSupportYear)
          : gicNormalizeYear(data['supportYear']),
    );
    final currentCapitalController =
        TextEditingController(text: (data['currentCapital'] ?? '').toString());
    final remarksController =
        TextEditingController(text: (data['followUpRemarks'] ?? '').toString());
    final Set<String> supportProvided = gicSupportTags(data).toSet();
    DateTime? lastFollowUp = gicFollowUpDate(data);
    bool isModel = (data['isModel'] ?? false) == true;
    String progressionStatus =
        isModel ? gicModelProgression : gicProgressionOf(data);
    final String originalDepartment = (data['department'] ?? '').toString().trim();
    String? editDepartment = _safeEnterpriseSector(originalDepartment);
    bool isSaving = false;

    showDialog(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Row(
            children: [
              IconBubble(icon: Icons.edit_rounded, color: AppPalette.teal, size: 38),
              const SizedBox(width: 12),
              const Expanded(
                child: Text("Edit Enterprise",
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              ),
            ],
          ),
          content: SizedBox(
            width: AppPalette.dialogWidth(context, max: 520),
            child: SingleChildScrollView(
              child: Form(
                key: editFormKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _pairFields(
                      _buildField(lmisController, "LMIS #", Icons.tag),
                      _buildField(nameController, "Enterprise Name", Icons.business),
                      gap: 12,
                    ),
                    const SizedBox(height: 14),
                    _pairFields(
                      _buildField(repNameController, "Representative", Icons.person),
                      _buildField(phoneController, "Phone", Icons.phone, isPhone: true),
                      gap: 12,
                    ),
                    const SizedBox(height: 14),
                    _pairFields(
                      _buildField(sectorController, "Sector", Icons.category),
                      _buildField(subSectorController, "Sub Sector", Icons.account_tree),
                      gap: 12,
                    ),
                    const SizedBox(height: 14),
                    DropdownButtonFormField<String>(
                      initialValue: editDepartment,
                      isExpanded: true,
                      decoration: appInputDecoration(
                        label: "Owning Department",
                        icon: Icons.account_tree_outlined,
                      ).copyWith(hintText: "Select owning department"),
                      items: [
                        for (final s in _enterpriseSectors)
                          DropdownMenuItem(value: s, child: Text(s)),
                      ],
                      onChanged: (v) => setDialogState(() => editDepartment = v),
                    ),
                    const SizedBox(height: 14),
                    _pairFields(
                      _buildField(woredaController, "Woreda", Icons.map),
                      _buildField(initialCapitalController, "Initial Capital (ETB)", Icons.payments_outlined, isNumber: true),
                      gap: 12,
                    ),
                    const SizedBox(height: 14),
                    _pairFields(
                      _buildField(maleCountController, "Male Operators", Icons.male, isNumber: true),
                      _buildField(femaleCountController, "Female Operators", Icons.female, isNumber: true),
                      gap: 12,
                    ),
                    const SizedBox(height: 14),
                    _pairFields(
                      _buildField(supportYearController, "Support Year (ዓ.ም)", Icons.calendar_month_rounded, isNumber: true),
                      DropdownButtonFormField<String>(
                        initialValue: gicProgressionStatuses.contains(progressionStatus)
                            ? progressionStatus
                            : gicActiveProgression,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: "Progression Status (ቆይታ)",
                          prefixIcon: Icon(Icons.trending_up_rounded, size: 20),
                        ),
                        items: [
                          for (final s in gicProgressionStatuses)
                            DropdownMenuItem(
                              value: s,
                              child: Text(s, overflow: TextOverflow.ellipsis, style: gicAmharicStyle.copyWith(fontSize: 13)),
                            ),
                        ],
                        onChanged: (v) => setDialogState(() {
                          progressionStatus = v ?? gicActiveProgression;
                          if (progressionStatus == gicModelProgression) isModel = true;
                        }),
                      ),
                      gap: 12,
                    ),
                    const SizedBox(height: 14),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text("Support Provided",
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Colors.blueGrey.shade700)),
                    ),
                    const SizedBox(height: 6),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          for (final option in gicSupportProvidedOptions)
                            FilterChip(
                              label: Text(option, style: const TextStyle(fontSize: 12)),
                              selected: supportProvided.contains(option),
                              onSelected: (sel) => setDialogState(() {
                                if (sel) {
                                  supportProvided.add(option);
                                } else {
                                  supportProvided.remove(option);
                                }
                              }),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    _buildField(currentCapitalController, "Current Capital / Avg. Monthly Income (ETB) — optional", Icons.trending_up, isNumber: true, isOptional: true),
                    const SizedBox(height: 10),
                    InkWell(
                      onTap: () async {
                        final picked = await showDatePicker(
                          context: dialogContext,
                          initialDate: lastFollowUp ?? DateTime.now(),
                          firstDate: DateTime(2015),
                          lastDate: DateTime(DateTime.now().year + 2),
                        );
                        if (picked != null) setDialogState(() => lastFollowUp = picked);
                      },
                      child: InputDecorator(
                        decoration: const InputDecoration(
                          labelText: "Last Follow-Up Date",
                          prefixIcon: Icon(Icons.event_available_outlined, size: 20),
                        ),
                        child: Text(
                          lastFollowUp == null ? 'Select date (optional)' : gicFormatDate(lastFollowUp),
                          style: TextStyle(fontSize: 14, color: lastFollowUp == null ? Colors.blueGrey : Colors.black87),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextFormField(
                      controller: remarksController,
                      maxLines: 2,
                      decoration: appInputDecoration(label: "Follow-Up Remarks", icon: Icons.notes_rounded),
                    ),
                    const SizedBox(height: 10),
                    Container(
                      decoration: BoxDecoration(
                        color: Colors.amber.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.amber.withValues(alpha: 0.3)),
                      ),
                      child: SwitchListTile(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                        dense: true,
                        activeThumbColor: Colors.amber,
                        title: const Text("Model Enterprise Status",
                            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                        subtitle: const Text(
                            "Showcases this enterprise as a model partner for students.",
                            style: TextStyle(fontSize: 11.5)),
                        value: isModel,
                        onChanged: (v) => setDialogState(() {
                          isModel = v;
                          if (v) {
                            progressionStatus = gicModelProgression;
                          } else if (progressionStatus == gicModelProgression) {
                            progressionStatus = gicActiveProgression;
                          }
                        }),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: isSaving ? null : () => Navigator.pop(dialogContext),
              child: const Text("Cancel", style: TextStyle(color: Colors.blueGrey)),
            ),
            GradientButton(
              label: isSaving ? "Saving..." : "Save Changes",
              icon: Icons.save_rounded,
              width: 165,
              height: 44,
              fontSize: 13,
              onPressed: isSaving
                  ? null
                  : () async {
                      if (!(editFormKey.currentState?.validate() ?? false)) return;
                      setDialogState(() => isSaving = true);
                      try {
                        final int m = int.tryParse(maleCountController.text.trim()) ?? 0;
                        final int f = int.tryParse(femaleCountController.text.trim()) ?? 0;
                        final String newProgression =
                            isModel ? gicModelProgression : progressionStatus;
                        final bool oldModel = (data['isModel'] ?? false) == true;
                        final List<Map<String, dynamic>> audit = [];
                        if (newProgression != gicProgressionOf(data)) {
                          audit.add(_auditEntry('progressionStatus',
                              gicProgressionOf(data), newProgression));
                        }
                        if (isModel != oldModel) {
                          audit.add(_auditEntry('modelStatus',
                              oldModel ? 'Model' : 'Standard',
                              isModel ? 'Model' : 'Standard'));
                        }
                        final bool unique = await _confirmEnterpriseUniqueness(
                          lmis: lmisController.text,
                          phone: phoneController.text,
                          excludeId: doc.id,
                        );
                        if (!unique) {
                          if (mounted) setDialogState(() => isSaving = false);
                          return;
                        }
                        await doc.reference.update({
                          'lmis': lmisController.text.trim(),
                          'entName': nameController.text.trim(),
                          'repName': repNameController.text.trim(),
                          'phone': phoneController.text.trim(),
                          'sector': sectorController.text.trim(),
                          'subSector': subSectorController.text.trim(),
                          'department': editDepartment ?? originalDepartment,
                          'woreda': woredaController.text.trim(),
                          'initialCapital': double.tryParse(initialCapitalController.text.trim()) ?? 0.0,
                          'maleCount': m,
                          'femaleCount': f,
                          'totalCount': m + f,
                          'isModel': isModel,
                          'supportYear': supportYearController.text.trim(),
                          'progressionStatus': newProgression,
                          'supportProvided': supportProvided.toList(),
                          'currentCapital': currentCapitalController.text.trim().isEmpty
                              ? null
                              : double.tryParse(currentCapitalController.text.trim()),
                          'lastFollowUp': lastFollowUp == null
                              ? null
                              : Timestamp.fromDate(lastFollowUp!),
                          'followUpRemarks': remarksController.text.trim(),
                          'updatedBy':
                              FirebaseAuth.instance.currentUser?.email ?? 'Unknown user',
                          if (audit.isNotEmpty) 'auditHistory': FieldValue.arrayUnion(audit),
                          'updatedAt': FieldValue.serverTimestamp(),
                        });
                        if (!mounted) return;
                        if (!context.mounted) return;
                        Navigator.pop(dialogContext);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text("${nameController.text.trim()} updated successfully."),
                            behavior: SnackBarBehavior.floating,
                            backgroundColor: const Color(0xFF16A34A),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                        );
                      } catch (e) {
                        if (!mounted) return;
                        setDialogState(() => isSaving = false);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text("Update failed: $e"),
                            behavior: SnackBarBehavior.floating,
                            backgroundColor: const Color(0xFFDC2626),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                        );
                      }
                    },
            ),
          ],
        ),
      ),
    ).whenComplete(() {
      nameController.dispose();
      lmisController.dispose();
      sectorController.dispose();
      subSectorController.dispose();
      repNameController.dispose();
      phoneController.dispose();
      maleCountController.dispose();
      femaleCountController.dispose();
      initialCapitalController.dispose();
      woredaController.dispose();
      supportYearController.dispose();
      currentCapitalController.dispose();
      remarksController.dispose();
    });
  }

  // --- 3c. DELETE ENTERPRISE (CONFIRMATION REQUIRED) ---
  Future<void> _confirmDeleteEnterprise(DocumentSnapshot doc, Map<String, dynamic> data) async {
    final String name = (data['entName'] ?? 'this enterprise').toString();
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        icon: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.red.withValues(alpha: 0.08),
            shape: BoxShape.circle,
          ),
          child: const Icon(Icons.delete_forever_rounded, color: Color(0xFFDC2626), size: 30),
        ),
        title: const Text("Delete Enterprise?",
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        content: Text(
          'Are you sure you want to delete "$name" from the registry?\n\n'
          'This will permanently remove the enterprise record. This action cannot be undone.',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 13.5, height: 1.5),
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text("Cancel", style: TextStyle(color: Colors.blueGrey)),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFDC2626),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            ),
            onPressed: () => Navigator.pop(dialogContext, true),
            icon: const Icon(Icons.delete_rounded, size: 18),
            label: const Text("Delete"),
          ),
        ],
      ),
    );

    if (confirmed != true) return;
    try {
      await doc.reference.delete();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text("$name removed from the registry."),
          behavior: SnackBarBehavior.floating,
          backgroundColor: const Color(0xFFDC2626),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text("Delete failed: $e"),
          behavior: SnackBarBehavior.floating,
          backgroundColor: const Color(0xFFDC2626),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      );
    }
  }

  // --- 4. MAIN BUILDER ---
  @override
  Widget build(BuildContext context) {
    final bool isWide =
        MediaQuery.of(context).size.width >= AppPalette.desktopBreakpoint;
    final bool isMobile = MediaQuery.of(context).size.width < 700;
    return Scaffold(
      backgroundColor: const Color(0xFFF1F5F9),
      // On narrow screens the fixed 280px sidebar would crush the content, so
      // it collapses into a hamburger drawer instead of a side rail.
      drawer: isWide
          ? null
          : Drawer(
              width: 280,
              elevation: 0,
              backgroundColor: Colors.transparent,
              child: DeanSidebar(
                currentIndex: _currentIndex,
                onTabSelected: (index) {
                  Navigator.of(context).pop();
                  if (index == 9) {
                    _handleLogout();
                  } else {
                    setState(() => _currentIndex = index);
                  }
                },
              ),
            ),
      body: Row(
        children: [
          if (isWide)
            DeanSidebar(
              currentIndex: _currentIndex,
              onTabSelected: (index) {
                if (index == 9) {
                  _handleLogout();
                } else {
                  setState(() => _currentIndex = index);
                }
              },
            ),
          Expanded(
            child: Column(
              children: [
                _buildHeader(isWide: isWide, isMobile: isMobile),
                Expanded(
                  child: IndexedStack(
                    index: _currentIndex,
                    children: [
                      _buildOverview(),           // 0: Home
                      _buildEnterpriseDatabase(),      // 1: Registry
                      _buildGISMapView(),               // 2: Map
                      _buildModelEnterpriseView(),     // 3: Model Enterprises
                      _buildStaffManagement(),// 4: Stats
                      _buildSupportReportsView(),      // 5: Reports (REPLACED PLACEHOLDER)
                      _buildPlanReviewView(),   // 6: Plan Approvals (Dean Review)
                      _buildScheduleOverviewView(), // 7: Schedules (read-only)
                      _buildSettingsView(),          // 8: Settings
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader({required bool isWide, bool isMobile = false}) {
    return Container(
      height: 74,
      padding: EdgeInsets.symmetric(horizontal: isMobile ? 8 : (isWide ? 30 : 12)),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(bottom: BorderSide(color: AppPalette.border)),
      ),
      child: Row(
        children: [
          if (!isWide)
            Builder(
              builder: (ctx) => IconButton(
                icon: const Icon(Icons.menu_rounded, color: AppPalette.primary),
                tooltip: "Menu",
                onPressed: () => Scaffold.of(ctx).openDrawer(),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
              ),
            ),
          if (isWide) ...[
            const Icon(Icons.account_balance_rounded, color: AppPalette.primary, size: 26),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Text(
              isMobile ? "Dean Portal" : "Dean Portal · GIC",
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(fontSize: isMobile ? 16 : 18, fontWeight: FontWeight.w800, color: AppPalette.textPrimary),
            ),
          ),
          if (isWide)
            GradientButton(
              label: "Broadcast",
              icon: Icons.campaign_rounded,
              width: 130,
              height: 40,
              fontSize: 13,
              onPressed: _showBroadcastDialog,
            )
          else
            IconButton(
              icon: const Icon(Icons.campaign_rounded, color: AppPalette.primary),
              tooltip: "Broadcast",
              onPressed: _showBroadcastDialog,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            ),
          SizedBox(width: isMobile ? 2 : (isWide ? 14 : 4)),
          const NotificationBell(scope: NotificationScope(role: 'dean')),
          SizedBox(width: isMobile ? 2 : (isWide ? 10 : 2)),
          IconButton(
            icon: const Icon(Icons.file_download, color: AppPalette.primary),
            onPressed: _exportToExcel,
            tooltip: "Export to Excel",
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
          ),
          if (isWide) ...[
            const SizedBox(width: 10),
            Container(width: 1, height: 30, color: AppPalette.border),
          ],
          SizedBox(width: isWide ? 14 : 4),
          const UserAccountMenuButton(
            radius: 18,
            backgroundColor: AppPalette.primary,
            foregroundColor: Colors.white,
          ),
        ],
      ),
    );
  }

 // --- Enterprise registry: support-year helpers ---
  // All year tabs available: every year found on a record, the years added via
  // the "+" tab, and the current Ethiopian year, newest first.
  List<String> _supportYearsFrom(Iterable<DocumentSnapshot> docs) {
    final years = <String>{
      gicCurrentSupportYear().toString(),
      ..._customSupportYears,
    };
    for (final doc in docs) {
      final data = doc.data() as Map<String, dynamic>?;
      final year = gicNormalizeYear(data?['supportYear']);
      if (year.isNotEmpty) years.add(year);
    }
    years.removeAll(_deletedSupportYears);
    final list = years.toList()..sort((a, b) => b.compareTo(a));
    return list;
  }

  Future<void> _loadSupportYearConfig() async {
    final config = await SupportYearConfig.load();
    if (!mounted) return;
    setState(() {
      _customSupportYears.addAll(config.customYears);
      _deletedSupportYears.addAll(config.deletedYears);
    });
  }

  Future<void> _saveSupportYearConfig() => SupportYearConfig(
        customYears: _customSupportYears,
        deletedYears: _deletedSupportYears,
      ).save();

  // --- Registry sector/category tabs ---
  /// Category tabs for one support year: Construction and Trade first, then
  /// every custom category added on that year's tab bar.
  List<String> _sectorTabsFor(String year) {
    final tabs = <String>{..._defaultSectorTabs};
    if (year != allSupportYears) {
      tabs.addAll(_customSectorTabs[year] ?? const <String>{});
    }
    return tabs.toList();
  }

  /// Switch the active year tab and re-scope the category filter. All Years
  /// hides the category tabs, so its category filter is cleared.
  void _selectSupportYear(String year) {
    setState(() {
      _selectedSupportYear = year;
      _registryPage = 0;
      _sectorTab = year == allSupportYears ? '' : _sectorTabsFor(year).first;
    });
  }

  Future<void> _loadSectorTabConfig() async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection('settings')
          .doc('sector_tabs')
          .get();
      final raw = doc.data()?['tabs'];
      if (raw is Map) {
        final loaded = <String, Set<String>>{};
        raw.forEach((key, value) {
          final year = gicNormalizeYear(key);
          if (year.isEmpty || value is! List) return;
          final tabs = value
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toSet();
          if (tabs.isNotEmpty) loaded[year] = tabs;
        });
        if (!mounted) return;
        setState(() => _customSectorTabs.addAll(loaded));
      }
    } catch (_) {
      // Custom categories are optional; defaults still work offline.
    }
  }

  Future<void> _saveSectorTabConfig() async {
    try {
      await FirebaseFirestore.instance
          .collection('settings')
          .doc('sector_tabs')
          .set({
        'tabs': {
          for (final entry in _customSectorTabs.entries)
            entry.key: entry.value.toList()..sort(),
        },
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (_) {
      // The tab bar still works from local state when the write fails.
    }
  }

  Future<void> _addSectorTab(String year) async {
    final category = await showDialog<String>(
      context: context,
      builder: (_) => _SectorTabDialog(
        year: year,
        existingTabs: _sectorTabsFor(year),
      ),
    );
    if (category == null || !mounted) return;
    setState(() {
      _customSectorTabs.putIfAbsent(year, () => <String>{}).add(category);
      _sectorTab = category;
      _registryPage = 0;
    });
    await _saveSectorTabConfig();
  }

  Future<void> _addSupportYear(List<String> existingYears) async {
    final year = await showAddSupportYearDialog(context,
        existingYears: existingYears);
    if (year == null || !mounted) return;
    setState(() {
      _customSupportYears.add(year);
      _deletedSupportYears.remove(year);
      _selectedSupportYear = year;
      _sectorTab = _sectorTabsFor(year).first;
      _registryPage = 0;
    });
    await _saveSupportYearConfig();
  }

  Future<void> _editSupportYear(
      String year, List<String> existingYears) async {
    final updated = await showEditSupportYearDialog(
      context,
      currentYear: year,
      existingYears: existingYears,
    );
    if (updated == null || updated == year || !mounted) return;
    setState(() {
      if (_customSupportYears.remove(year)) {
        _customSupportYears.add(updated);
      }
      _deletedSupportYears.remove(updated);
      // Custom category tabs travel with the renamed year.
      final movedTabs = _customSectorTabs.remove(year);
      if (movedTabs != null) {
        _customSectorTabs.putIfAbsent(updated, () => <String>{}).addAll(movedTabs);
      }
      // Keep the edited year selected under its new value.
      if (_selectedSupportYear == year) {
        _selectedSupportYear = updated;
        _sectorTab = _sectorTabsFor(updated).first;
      }
      _registryPage = 0;
    });
    await _saveSupportYearConfig();
    await _saveSectorTabConfig();
    await renameSupportYearRecords(year, updated);
  }

  Future<void> _deleteSupportYear(String year) async {
    final confirmed = await showDeleteSupportYearDialog(context, year: year);
    if (!confirmed || !mounted) return;
    setState(() {
      _customSupportYears.remove(year);
      // Hide the tab even when records still reference the year.
      _deletedSupportYears.add(year);
      _customSectorTabs.remove(year);
      if (_selectedSupportYear == year) {
        _selectedSupportYear = allSupportYears;
        _sectorTab = '';
      }
      _registryPage = 0;
    });
    await _saveSupportYearConfig();
    await _saveSectorTabConfig();
  }

  // --- Field support reports: year tab management ---
  Future<void> _loadReportYearConfig() async {
    final config =
        await SupportYearConfig.load(docId: SupportYearConfig.reportsDocument);
    if (!mounted) return;
    setState(() {
      _reportCustomYears.addAll(config.customYears);
      _reportDeletedYears.addAll(config.deletedYears);
    });
  }

  Future<void> _saveReportYearConfig() => SupportYearConfig(
        customYears: _reportCustomYears,
        deletedYears: _reportDeletedYears,
      ).save(docId: SupportYearConfig.reportsDocument);

  Future<void> _addReportYear(List<String> existingYears) async {
    final year = await showAddSupportYearDialog(context,
        existingYears: existingYears);
    if (year == null || !mounted) return;
    setState(() {
      _reportCustomYears.add(year);
      _reportDeletedYears.remove(year);
      _reportYear = year;
    });
    await _saveReportYearConfig();
  }

  Future<void> _editReportYear(String year, List<String> existingYears) async {
    final updated = await showEditSupportYearDialog(
      context,
      currentYear: year,
      existingYears: existingYears,
    );
    if (updated == null || updated == year || !mounted) return;
    setState(() {
      _reportCustomYears.add(updated);
      _reportDeletedYears.remove(updated);
      // Hide the old tab until its reports are retagged.
      _reportDeletedYears.add(year);
      // Keep the edited year selected under its new value.
      if (_reportYear == year) _reportYear = updated;
    });
    await _saveReportYearConfig();
    await renameSupportReportYears(year, updated);
  }

  Future<void> _deleteReportYear(String year) async {
    final confirmed = await showDeleteSupportYearDialog(context, year: year);
    if (!confirmed || !mounted) return;
    setState(() {
      _reportCustomYears.remove(year);
      // Hide the tab even when reports still carry that year.
      _reportDeletedYears.add(year);
      if (_reportYear == year) _reportYear = allSupportYears;
    });
    await _saveReportYearConfig();
  }

  // Open the dynamic report generator for the enterprises currently in scope.
  void _openEnterpriseReports(List<DocumentSnapshot> docs,
      {Map<String, dynamic>? initialData, String? initialId}) {
    final user = FirebaseAuth.instance.currentUser;
    final String displayName = (user?.displayName ?? '').trim();
    showEnterpriseReportGenerator(
      context,
      enterprises: docs
          .map((d) => ReportEnterprise(
              id: d.id,
              data: (d.data() as Map<String, dynamic>?) ?? const <String, dynamic>{}))
          .toList(),
      activeSupportYear: _selectedSupportYear == allSupportYears
          ? gicCurrentSupportYear().toString()
          : _selectedSupportYear,
      availableYears: _supportYearsFrom(docs),
      initialEnterprise: initialData == null
          ? null
          : ReportEnterprise(id: initialId ?? '', data: initialData),
      preparedByName:
          displayName.isEmpty ? (user?.email ?? 'Dean') : displayName,
      preparedByRole: 'Dean',
      preparedByDepartment: 'College Administration',
    );
  }

  Future<void> _toggleModel(DocumentSnapshot doc, Map<String, dynamic> data) async {
    final bool oldModel = (data['isModel'] ?? false) == true;
    final bool newModel = !oldModel;
    final String current = gicProgressionOf(data);
    final String next = newModel
        ? gicModelProgression
        : (current == gicModelProgression ? gicActiveProgression : current);
    await doc.reference.update({
      'isModel': newModel,
      'progressionStatus': next,
      'updatedBy': FirebaseAuth.instance.currentUser?.email ?? 'Unknown user',
      'auditHistory': FieldValue.arrayUnion([
        _auditEntry('modelStatus', oldModel ? 'Model' : 'Standard',
            newModel ? 'Model' : 'Standard'),
        if (next != current) _auditEntry('progressionStatus', current, next),
      ]),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  // Compact comparison of the active Support Year against the previous year.
  Widget? _buildYearComparison(List<DocumentSnapshot> deptDocs) {
    final int? active = int.tryParse(_selectedSupportYear);
    if (active == null) return null;
    final String previous = (active - 1).toString();

    List<DocumentSnapshot> forYear(String year) => deptDocs
        .where((d) =>
            gicNormalizeYear((d.data() as Map<String, dynamic>?)?['supportYear']) ==
            year)
        .toList();

    int maleOf(List<DocumentSnapshot> docs) => docs.fold(
        0,
        (acc, d) =>
            acc +
            (((d.data() as Map<String, dynamic>?)?['maleCount'] as num?)
                    ?.toInt() ??
                0));
    int femaleOf(List<DocumentSnapshot> docs) => docs.fold(
        0,
        (acc, d) =>
            acc +
            (((d.data() as Map<String, dynamic>?)?['femaleCount'] as num?)
                    ?.toInt() ??
                0));
    int modelOf(List<DocumentSnapshot> docs) => docs
        .where((d) => (d.data() as Map<String, dynamic>?)?['isModel'] == true)
        .length;

    try {
      final current = forYear(active.toString());
      final prior = forYear(previous);
      final int cMale = maleOf(current);
      final int cFemale = femaleOf(current);
      final int pMale = maleOf(prior);
      final int pFemale = femaleOf(prior);
      return SupportYearComparisonStrip(
        activeYear: active.toString(),
        previousYear: previous,
        enterprises: current.length,
        previousEnterprises: prior.length,
        male: cMale,
        previousMale: pMale,
        female: cFemale,
        previousFemale: pFemale,
        total: cMale + cFemale,
        previousTotal: pMale + pFemale,
        model: modelOf(current),
        previousModel: modelOf(prior),
      );
    } catch (_) {
      return null;
    }
  }

 Widget _buildEnterpriseDatabase() {
    final bool narrow =
        MediaQuery.sizeOf(context).width < AppPalette.mobileBreakpoint;
    final double gutter = AppPalette.pageGutter(context);
    return Container(
      margin: EdgeInsets.all(gutter),
      padding: EdgeInsets.all(narrow ? 14 : 20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(15),
        boxShadow: [
          BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10)
        ],
      ),
      child: Column(
        children: [
          // --- HEADER & SEARCH BAR ---
          Wrap(
            spacing: 10,
            runSpacing: 10,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text("Enterprise Registry",
                  style: TextStyle(
                      fontSize: narrow ? 19 : 22, fontWeight: FontWeight.bold)),

              SizedBox(
                width: narrow ? double.infinity : 280,
                child: TextField(
                  controller: _searchController,
                  decoration: InputDecoration(
                    hintText: "Search by Name or LMIS...",
                    prefixIcon: const Icon(Icons.search, size: 20),
                    contentPadding: const EdgeInsets.symmetric(vertical: 0),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10)),
                    suffixIcon: _searchQuery.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear),
                            onPressed: () {
                              _searchController.clear();
                              setState(() {
                                _searchQuery = "";
                                _registryPage = 0;
                              });
                            })
                        : null,
                  ),
                  onChanged: (value) {
                    setState(() {
                      _searchQuery = value.toLowerCase();
                      _registryPage = 0;
                    });
                  },
                ),
              ),

              // Optional department filter — the Dean sees every department.
              SizedBox(
                width: narrow ? double.infinity : 190,
                child: DropdownButtonFormField<String>(
                  initialValue: _deptFilter,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: "Department",
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10)),
                  ),
                  items: [
                    const DropdownMenuItem(
                        value: 'All', child: Text("All Departments")),
                    for (final d in _collegeDepartments)
                      DropdownMenuItem(
                          value: d,
                          child: Text(d, overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: (v) => setState(() {
                    _deptFilter = v ?? 'All';
                    _registryPage = 0;
                  }),
                ),
              ),

              GradientButton(
                label: "New Enterprise",
                icon: Icons.add,
                width: narrow ? double.infinity : 170,
                height: 46,
                fontSize: 13,
                onPressed: _showAddEnterpriseForm,
              ),
            ],
          ),
          const SizedBox(height: 12),

          // --- DYNAMIC YEAR REPORT BANNER ---
          SupportYearReportBanner(selectedYear: _selectedSupportYear),
          const SizedBox(height: 8),

          // --- FILTERED DATA TABLE ---
          Expanded(
            child: StreamBuilder<QuerySnapshot>(
              stream: FirebaseFirestore.instance
                  .collection('enterprises')
                  .orderBy('timestamp', descending: true)
                  .snapshots(),
              builder: (context, snapshot) {
                if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());

                final allDocs = snapshot.data!.docs;
                final years = _supportYearsFrom(allDocs);

                // Department filter (Dean sees all departments by default).
                final deptDocs = allDocs.where((doc) {
                  final data = doc.data() as Map<String, dynamic>? ??
                      const <String, dynamic>{};
                  return _deptFilter == 'All' ||
                      (data['department'] ?? '').toString() == _deptFilter;
                }).toList();

                // Year tab filter.
                final yearDocs = _selectedSupportYear == allSupportYears
                    ? deptDocs
                    : deptDocs.where((doc) {
                        final data = doc.data() as Map<String, dynamic>? ??
                            const <String, dynamic>{};
                        return gicNormalizeYear(data['supportYear']) ==
                            _selectedSupportYear;
                      }).toList();

                // Year-scoped sector/category filter. All Years browses every
                // enterprise; a specific year shows one category at a time.
                final bool categoryScoped =
                    _selectedSupportYear != allSupportYears;
                final categoryDocs = !categoryScoped
                    ? yearDocs
                    : yearDocs.where((doc) {
                        final data = doc.data() as Map<String, dynamic>? ??
                            const <String, dynamic>{};
                        return _enterpriseMatchesCategory(data, _sectorTab);
                      }).toList();

                final filteredDocs = categoryDocs.where((doc) {
                  final data = doc.data() as Map<String, dynamic>;
                  final name = (data['entName'] ?? "").toString().toLowerCase();
                  final lmis = (data['lmis'] ?? "").toString().toLowerCase();
                  return name.contains(_searchQuery) ||
                      lmis.contains(_searchQuery);
                }).toList();

                // Page the registry so only one readable screenful of
                // enterprises (10 / 15 / 25, default 15) is laid out at a time.
                final int pageCount =
                    ((filteredDocs.length + _registryPageSize - 1) ~/
                            _registryPageSize)
                        .clamp(1, 9999);
                final int page = _registryPage.clamp(0, pageCount - 1);
                final int pageStart = page * _registryPageSize;
                final pageDocs = filteredDocs
                    .skip(pageStart)
                    .take(_registryPageSize)
                    .toList();

                final Widget? yearComparison = _buildYearComparison(deptDocs);

                return Column(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (yearComparison != null) yearComparison,
                            if (categoryScoped) _buildSectorTabBar(),
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                minHeight:
                                    (MediaQuery.sizeOf(context).height * 0.62)
                                        .clamp(560.0, 720.0),
                              ),
                              child: filteredDocs.isEmpty
                                  ? EnterpriseRegistryEmptyState(
                                      title: _searchQuery.isNotEmpty
                                          ? "No enterprises found matching '$_searchQuery'"
                                          : _selectedSupportYear ==
                                                  allSupportYears
                                              ? "No enterprises registered yet."
                                              : "No ${_sectorTab.isEmpty ? '' : '$_sectorTab '}enterprises found for $_selectedSupportYear ዓ.ም.",
                                      subtitle:
                                          "Try another year tab, or clear the search and filters.",
                                      actions: [
                                        if (_searchQuery.isNotEmpty)
                                          OutlinedButton.icon(
                                            onPressed: () {
                                              _searchController.clear();
                                              setState(() {
                                                _searchQuery = "";
                                                _registryPage = 0;
                                              });
                                            },
                                            icon: const Icon(Icons.clear,
                                                size: 16),
                                            label: const Text("Clear Search"),
                                          ),
                                        if (_selectedSupportYear !=
                                            allSupportYears)
                                          OutlinedButton.icon(
                                            onPressed: () => _selectSupportYear(
                                                allSupportYears),
                                            icon: const Icon(
                                                Icons.calendar_view_month,
                                                size: 16),
                                            label: const Text("View All Years"),
                                          ),
                                        if (_deptFilter != 'All')
                                          OutlinedButton.icon(
                                            onPressed: () => setState(
                                                () => _deptFilter = 'All'),
                                            icon: const Icon(
                                                Icons.filter_alt_off,
                                                size: 16),
                                            label:
                                                const Text("Clear Department"),
                                          ),
                                      ],
                                    )
                                  : _buildEnterpriseRecords(pageDocs, deptDocs,
                                      startIndex: pageStart),
                            ),
                            const SizedBox(height: 4),
                            if (pageCount > 1)
                              _buildRegistryPager(
                                  page, pageCount, filteredDocs.length),

                            // --- THE COUNTER FOOTER ---
                            const Divider(height: 16),
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: narrow
                                  ? Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Text(
                                          _searchQuery.isEmpty
                                              ? "Total Records: ${categoryDocs.length}"
                                              : "Found ${filteredDocs.length} of ${categoryDocs.length} enterprises",
                                          style: const TextStyle(
                                              fontWeight: FontWeight.bold,
                                              color: Colors.blueGrey),
                                        ),
                                        const SizedBox(height: 4),
                                        Align(
                                          alignment: Alignment.centerLeft,
                                          child: _buildRowsPerPageSelector(),
                                        ),
                                        const SizedBox(height: 4),
                                        TextButton.icon(
                                          onPressed: () =>
                                              _openEnterpriseReports(deptDocs),
                                          icon: const Icon(
                                              Icons.summarize_outlined),
                                          label: const Text("Generate Report"),
                                        ),
                                        TextButton.icon(
                                          onPressed: () => _exportToExcel(
                                              supportYear:
                                                  _selectedSupportYear),
                                          icon: const Icon(Icons.file_download),
                                          label: Text(_selectedSupportYear ==
                                                  allSupportYears
                                              ? "Export to Excel"
                                              : "Export $_selectedSupportYear to Excel"),
                                        ),
                                      ],
                                    )
                                  : Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Expanded(
                                          child: Text(
                                            _searchQuery.isEmpty
                                                ? "Total Records: ${categoryDocs.length}"
                                                : "Found ${filteredDocs.length} of ${categoryDocs.length} enterprises",
                                            style: const TextStyle(
                                                fontWeight: FontWeight.bold,
                                                color: Colors.blueGrey),
                                          ),
                                        ),
                                        _buildRowsPerPageSelector(),
                                        const SizedBox(width: 8),
                                        Wrap(
                                          spacing: 4,
                                          alignment: WrapAlignment.end,
                                          children: [
                                            TextButton.icon(
                                              onPressed: () =>
                                                  _openEnterpriseReports(
                                                      deptDocs),
                                              icon: const Icon(
                                                  Icons.summarize_outlined),
                                              label:
                                                  const Text("Generate Report"),
                                            ),
                                            TextButton.icon(
                                              onPressed: () => _exportToExcel(
                                                  supportYear:
                                                      _selectedSupportYear),
                                              icon: const Icon(
                                                  Icons.file_download),
                                              label: Text(_selectedSupportYear ==
                                                      allSupportYears
                                                  ? "Export to Excel"
                                                  : "Export $_selectedSupportYear to Excel"),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                            ),
                          ],
                        ),
                      ),
                    ),

                    // --- EXCEL-STYLE YEAR TABS (docked at the card bottom) ---
                    SupportYearTabBar(
                      years: years,
                      selectedYear: _selectedSupportYear,
                      onYearSelected: _selectSupportYear,
                      onAddYear: () => _addSupportYear(years),
                      onYearEdit: (year) => _editSupportYear(year, years),
                      onYearDelete: _deleteSupportYear,
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// Category tab bar shown above the registry when a specific support year is
  /// selected: Construction, Trade, any custom categories for that year, and
  /// a "+" to add another one.
  Widget _buildSectorTabBar() {
    final tabs = _sectorTabsFor(_selectedSupportYear);
    return Container(
      height: 42,
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Row(
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12),
            child: Icon(Icons.category_outlined,
                size: 16, color: Color(0xFF64748B)),
          ),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final tab in tabs) _sectorTabChip(tab),
                  Tooltip(
                    message: 'Add a category for $_selectedSupportYear ዓ.ም',
                    child: InkWell(
                      onTap: () => _addSectorTab(_selectedSupportYear),
                      child: Container(
                        width: 42,
                        height: 42,
                        alignment: Alignment.center,
                        child: const Icon(Icons.add_rounded,
                            size: 20, color: Color(0xFF475569)),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectorTabChip(String tab) {
    final bool active = tab == _sectorTab;
    return Tooltip(
      message: 'Show $tab enterprises for $_selectedSupportYear ዓ.ም',
      child: InkWell(
        onTap: () => setState(() {
          _sectorTab = tab;
          _registryPage = 0;
        }),
        child: Container(
          height: 46,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? Colors.white : Colors.transparent,
            border: Border(
              right: const BorderSide(color: Color(0xFFE2E8F0)),
              bottom: BorderSide(
                color: active
                    ? AppPalette.primary
                    : Colors.transparent,
                width: 3,
              ),
            ),
          ),
          child: Text(
            tab,
            style: TextStyle(
              fontSize: 13,
              fontWeight: active ? FontWeight.w800 : FontWeight.w500,
              color: active
                  ? AppPalette.primary
                  : const Color(0xFF475569),
            ),
          ),
        ),
      ),
    );
  }

  /// A free-text sector matches a category tab when equal or containing it;
  /// records with no sector fall back to their owning department.
  bool _enterpriseMatchesCategory(
      Map<String, dynamic> data, String category) {
    final target = category.trim().toLowerCase();
    if (target.isEmpty) return true;
    final sector = (data['sector'] ?? '').toString().trim().toLowerCase();
    if (sector.isNotEmpty) {
      return sector == target || sector.contains(target);
    }
    final department =
        (data['department'] ?? '').toString().trim().toLowerCase();
    return department == target || department.contains(target);
  }

Widget _buildRowsPerPageSelector() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('Rows per page',
            style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
        const SizedBox(width: 6),
        DropdownButtonHideUnderline(
          child: DropdownButton<int>(
            value: _registryPageSize,
            isDense: true,
            borderRadius: BorderRadius.circular(8),
            style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFF334155)),
            items: [
              for (final size in _registryPageSizeOptions)
                DropdownMenuItem(value: size, child: Text('$size')),
            ],
            onChanged: (v) {
              if (v == null) return;
              setState(() {
                _registryPageSize = v;
                _registryPage = 0;
              });
            },
          ),
        ),
      ],
    );
  }

  Widget _buildRegistryPager(int page, int pageCount, int total) {
    final int from = page * _registryPageSize + 1;
    final int to = ((page + 1) * _registryPageSize).clamp(0, total);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 6,
        runSpacing: 4,
        children: [
          Text(
            '$from–$to of $total',
            style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
          ),
          IconButton(
            tooltip: 'Previous page',
            visualDensity: VisualDensity.compact,
            iconSize: 20,
            icon: const Icon(Icons.chevron_left_rounded),
            onPressed: page > 0
                ? () => setState(() => _registryPage = page - 1)
                : null,
          ),
          Text(
            'Page ${page + 1} of $pageCount',
            style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Color(0xFF475569)),
          ),
          IconButton(
            tooltip: 'Next page',
            visualDensity: VisualDensity.compact,
            iconSize: 20,
            icon: const Icon(Icons.chevron_right_rounded),
            onPressed: page < pageCount - 1
                ? () => setState(() => _registryPage = page + 1)
                : null,
          ),
        ],
      ),
    );
  }

  // Registry records: a compact card list on phones, the full table on larger
  // screens (the table itself scrolls horizontally when needed).
  Widget _buildEnterpriseRecords(
      List<DocumentSnapshot> filteredDocs, List<DocumentSnapshot> deptDocs,
      {int startIndex = 0}) {
    final bool narrow = MediaQuery.sizeOf(context).width < 700;
    if (narrow) {
      return ListView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: 8),
        itemCount: filteredDocs.length,
        itemBuilder: (context, index) {
          final doc = filteredDocs[index];
          final data = doc.data() as Map<String, dynamic>;
          return EnterpriseMobileCard(
            index: startIndex + index,
            data: data,
            onToggleModel: () => _toggleModel(doc, data),
            actions: [
              EnterpriseMobileAction(
                  icon: Icons.visibility_rounded,
                  tooltip: 'View Details',
                  color: const Color(0xFF2563EB),
                  onPressed: () => _showEnterpriseDetails(data)),
              EnterpriseMobileAction(
                  icon: Icons.edit_rounded,
                  tooltip: 'Edit / Update Progress',
                  color: const Color(0xFF0D9488),
                  onPressed: () => _showEditEnterpriseDialog(doc, data)),
              EnterpriseMobileAction(
                  icon: Icons.summarize_outlined,
                  tooltip: 'Generate Report',
                  color: const Color(0xFF7C3AED),
                  onPressed: () => _openEnterpriseReports(deptDocs,
                      initialData: data, initialId: doc.id)),
              EnterpriseMobileAction(
                  icon: Icons.delete_rounded,
                  tooltip: 'Delete Enterprise',
                  color: const Color(0xFFDC2626),
                  onPressed: () => _confirmDeleteEnterprise(doc, data)),
            ],
          );
        },
      );
    }
    // Fixed column widths keep the long Amharic status / support label from
    // spilling over its neighbouring cell; the table scrolls horizontally
    // when the viewport is narrower than the sum of the columns.
    const double wIndex = 40;
    const double wLmis = 100;
    const double wName = 210;
    const double wSector = 130;
    const double wDept = 150;
    const double wCount = 58;
    const double wProgression = 200;
    const double wCapital = 150;
    const double wRep = 160;
    const double wPhone = 120;
    const double wWoreda = 100;
    const double wLocation = 140;
    const double wModel = 64;
    const double wActions = 170;

    Widget headerCell(String label, double width) => SizedBox(
          width: width,
          child: Text(label,
              softWrap: true,
              style:
                  const TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5)),
        );
    Widget textCell(String text, double width, {TextStyle? style}) => SizedBox(
          width: width,
          child: Text(text, softWrap: true, style: style),
        );

    // Align keeps the table at its natural height inside the generous
    // minimum-height slot reserved for it above.
    return Align(
      alignment: Alignment.topLeft,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          headingRowColor: WidgetStateProperty.all(const Color(0xFFF1F5F9)),
          columnSpacing: 16,
          horizontalMargin: 12,
          dataRowMinHeight: 52,
          dataRowMaxHeight: 132,
          columns: [
            DataColumn(label: headerCell("#", wIndex)),
            DataColumn(label: headerCell("LMIS #", wLmis)),
            DataColumn(
                label: headerCell("የኢንተርፕራይዙ ስም / Enterprise Name", wName)),
            DataColumn(label: headerCell("የሙያ ዘርፍ / Sector", wSector)),
            DataColumn(label: headerCell("Owning Department", wDept)),
            DataColumn(label: headerCell("ወ / Male", wCount), numeric: true),
            DataColumn(label: headerCell("ሴ / Female", wCount), numeric: true),
            DataColumn(label: headerCell("ድ / Total", wCount), numeric: true),
            DataColumn(label: headerCell("ቆይታ / Progression", wProgression)),
            DataColumn(
                label: headerCell("Capital (Initial / Current)", wCapital)),
            DataColumn(label: headerCell("የተወካይ ስም / Representative", wRep)),
            DataColumn(label: headerCell("ስልክ ቁጥር / Phone", wPhone)),
            DataColumn(label: headerCell("ወረዳ / Woreda", wWoreda)),
            DataColumn(label: headerCell("ልዩ ቦታ / Location", wLocation)),
            DataColumn(label: headerCell("Model?", wModel)),
            DataColumn(label: headerCell("Actions", wActions)),
          ],
          rows: filteredDocs.asMap().entries.map((entry) {
            final int index = entry.key;
            final doc = entry.value;
            final data = doc.data() as Map<String, dynamic>;
            final bool isModel = data['isModel'] ?? false;
            final int male = (data['maleCount'] as num?)?.toInt() ?? 0;
            final int female = (data['femaleCount'] as num?)?.toInt() ?? 0;
            final String lat = (data['lat'] ?? '').toString();
            final String lng = (data['lng'] ?? '').toString();
            return DataRow(cells: [
              DataCell(textCell("${startIndex + index + 1}", wIndex)),
              DataCell(textCell((data['lmis'] ?? "").toString(), wLmis)),
              DataCell(textCell((data['entName'] ?? "").toString(), wName,
                  style: const TextStyle(fontWeight: FontWeight.w600))),
              DataCell(textCell((data['sector'] ?? "").toString(), wSector)),
              DataCell(textCell((data['department'] ?? "—").toString(), wDept)),
              DataCell(textCell("$male", wCount)),
              DataCell(textCell("$female", wCount)),
              DataCell(textCell("${male + female}", wCount,
                  style: const TextStyle(fontWeight: FontWeight.bold))),
              DataCell(SizedBox(
                  width: wProgression, child: gicProgressionCell(data))),
              DataCell(SizedBox(width: wCapital, child: gicCapitalCell(data))),
              DataCell(textCell((data['repName'] ?? "").toString(), wRep)),
              DataCell(textCell((data['phone'] ?? "").toString(), wPhone)),
              DataCell(textCell((data['woreda'] ?? "").toString(), wWoreda)),
              DataCell(textCell(
                lat.isEmpty && lng.isEmpty ? "—" : "$lat, $lng",
                wLocation,
                style: const TextStyle(fontSize: 12, color: Colors.blueGrey),
              )),
              DataCell(SizedBox(
                width: wModel,
                child: IconButton(
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints.tightFor(width: 36, height: 36),
                  icon: Icon(isModel ? Icons.star : Icons.star_border,
                      color: Colors.amber),
                  onPressed: () => _toggleModel(doc, data),
                ),
              )),
              DataCell(SizedBox(
                width: wActions,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  _actionIcon(
                      Icons.visibility_rounded,
                      "View Details",
                      const Color(0xFF2563EB),
                      () => _showEnterpriseDetails(data)),
                  const SizedBox(width: 6),
                  _actionIcon(
                      Icons.edit_rounded,
                      "Edit / Update Progress",
                      const Color(0xFF0D9488),
                      () => _showEditEnterpriseDialog(doc, data)),
                  const SizedBox(width: 6),
                  _actionIcon(
                      Icons.summarize_outlined,
                      "Generate Report",
                      const Color(0xFF7C3AED),
                      () => _openEnterpriseReports(deptDocs,
                          initialData: data, initialId: doc.id)),
                  const SizedBox(width: 6),
                  _actionIcon(
                      Icons.delete_rounded,
                      "Delete Enterprise",
                      const Color(0xFFDC2626),
                      () => _confirmDeleteEnterprise(doc, data)),
                ]),
              )),
            ]);
          }).toList(),
        ),
      ),
    );
  }
  Widget _buildModelEnterpriseView() {
  final bool narrow = MediaQuery.sizeOf(context).width < 700;
  return Container(
    margin: EdgeInsets.all(narrow ? 12 : 30),
    padding: EdgeInsets.all(narrow ? 12 : 25),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(15),
      border: Border.all(color: Colors.amber.shade200, width: 2),
      boxShadow: [
        BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10, offset: const Offset(0, 5))
      ],
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.stars, color: Colors.amber, size: 28),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text("Model Enterprise Quality Check", 
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: Color(0xFF1E293B))),
                Text("Reviewing high-performance status for Gofa Industrial College partners", 
                  style: TextStyle(color: Colors.blueGrey.shade400, fontSize: 13)),
              ],
            ),
          ],
        ),
        const SizedBox(height: 25),
        Expanded(
          child: StreamBuilder<QuerySnapshot>(
            stream: FirebaseFirestore.instance
                .collection('enterprises')
                .where('isModel', isEqualTo: true)
                .snapshots(),
            builder: (context, snapshot) {
              if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
              if (snapshot.data!.docs.isEmpty) {
                return const Center(child: Text("No Model Enterprises designated yet."));
              }

              return ListView.separated(
                itemCount: snapshot.data!.docs.length,
                separatorBuilder: (context, index) => const SizedBox(height: 12),
                itemBuilder: (context, index) {
                  final doc = snapshot.data!.docs[index];
                  final data = doc.data() as Map<String, dynamic>;

                  return Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFE2E8F0)),
                    ),
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                      leading: const CircleAvatar(
                        backgroundColor: Colors.amber,
                        child: Icon(Icons.business, color: Colors.white),
                      ),
                      title: Text(data['entName'] ?? "Unknown", 
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 4),
                          Text("LMIS: ${data['lmis']} | Woreda: ${data['woreda'] ?? 'N/A'}", 
                            style: const TextStyle(fontSize: 13)),
                          const SizedBox(height: 4),
                          Text("Initial Capital: ${formatInitialCapital(data['initialCapital'])}",
                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              _statusChip("Male: ${data['maleCount']}", Colors.blue),
                              const SizedBox(width: 8),
                              _statusChip("Female: ${data['femaleCount']}", Colors.pink),
                            ],
                          ),
                        ],
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.visibility, color: Colors.blueGrey),
                            onPressed: () => _showEnterpriseDetails(data),
                            tooltip: "Full Report",
                          ),
                          IconButton(
                            icon: const Icon(Icons.remove_circle_outline, color: Colors.redAccent),
                            onPressed: () => doc.reference.update({'isModel': false}),
                            tooltip: "Revoke Model Status",
                          ),
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    ),
  );
}

// Helper for quick info chips
Widget _statusChip(String label, Color color) {
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.1),
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: color.withValues(alpha: 0.3)),
    ),
    child: Text(label, style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.bold)),
  );
}

 void _handleLogout() async {
  bool? confirm = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text("Confirm Logout"),
      content: const Text("Are you sure you want to sign out of the GIC FOMIS Portal?"),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text("Cancel", style: TextStyle(color: Colors.grey)),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
          onPressed: () => Navigator.pop(context, true),
          child: const Text("Logout", style: TextStyle(color: Colors.white)),
        ),
      ],
    ),
  );

  if (confirm == true) {
    try {
      // This is all you need! 
      // AuthGate will see the change and show LoginScreen automatically.
      await FirebaseAuth.instance.signOut();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Logout failed: $e")),
        );
      }
    }
  }
}
void _deleteStaff(String docId, String name) {
  showDialog(
    context: context,
    builder: (context) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: const Text("Delete Staff Member?", textAlign: TextAlign.center),
      content: Text(
          "Are you sure you want to remove $name from the staff directory?\n\n"
          "This deletes their profile and directory access and cannot be undone. "
          "Their existing tasks and support reports are kept for your records."),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text("Cancel", style: TextStyle(color: AppPalette.textMuted))),
        GradientButton(
          label: "Delete",
          icon: Icons.delete_forever_rounded,
          width: 130,
          height: 44,
          fontSize: 13,
          colors: const [Color(0xFFF87171), Color(0xFFDC2626)],
          onPressed: () async {
            await FirebaseFirestore.instance.collection('users').doc(docId).delete();
            if (!context.mounted) return;
            Navigator.pop(context);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text("$name removed successfully")),
            );
          },
        ),
      ],
    ),
  );
}
void _editStaff(DocumentSnapshot doc) {
  // Use safe helpers so missing fields on legacy docs never throw
  // 'Bad state: field does not exist'.
  final nameController = TextEditingController(text: docStr(doc, 'name'));
  final deptController = TextEditingController(text: docStr(doc, 'department'));

  showDialog(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text("Edit Expert Profile", textAlign: TextAlign.center),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(controller: nameController, decoration: appInputDecoration(label: "Full Name", icon: Icons.person_outline)),
          const SizedBox(height: 12),
          TextField(controller: deptController, decoration: appInputDecoration(label: "Department", icon: Icons.account_tree_outlined)),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text("Cancel", style: TextStyle(color: AppPalette.textMuted))),
        GradientButton(
          label: "Update",
          icon: Icons.save_rounded,
          width: 150,
          height: 44,
          fontSize: 13,
          onPressed: () async {
            await FirebaseFirestore.instance.collection('users').doc(doc.id).update({
              'name': nameController.text,
              'department': deptController.text,
            });
            if (!context.mounted) return;
            Navigator.pop(context);
          },
        ),
      ],
    ),
  );
}
 Widget _kpiCard(String title, String value, IconData icon, Color color) {
  return MetricCard(
    title: title,
    value: value,
    subtitle: '',
    icon: icon,
    color: color,
  );
}

Widget _chartContainer(String title, Widget chart) {
  return Container(
    height: 350,
    padding: const EdgeInsets.all(20),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(15),
      boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10)],
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 15),
        Expanded(child: chart),
      ],
    ),
  );
}
Widget _buildSupportReportsView() {
  final bool narrow =
      MediaQuery.sizeOf(context).width < AppPalette.mobileBreakpoint;
  final double gutter = AppPalette.pageGutter(context);
  return Container(
    margin: EdgeInsets.all(gutter),
    padding: EdgeInsets.all(narrow ? 16 : 25),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(15),
      boxShadow: [
        BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10)
      ],
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionTitle(
          icon: Icons.summarize_outlined,
          title: "Field Support Reports",
          subtitle: "Completed visit reports submitted by field experts.",
        ),
        const SizedBox(height: 16),
        Expanded(
          child: StreamBuilder<QuerySnapshot>(
            stream: _supportReportsStream,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return Center(
                    child: Text("Error loading reports: ${snapshot.error}"));
              }

              final docs = snapshot.data?.docs ?? [];

              // Formats present in the current report set (newest first), so
              // the dropdown only offers formats that actually exist.
              final formats = <String>{};
              for (final doc in docs) {
                final data =
                    doc.data() as Map<String, dynamic>? ?? const <String, dynamic>{};
                final format = (data['reportTemplate'] ?? '').toString().trim();
                if (format.isNotEmpty) formats.add(format);
              }
              final formatOptions = formats.toList()..sort();
              final String activeFormat =
                  formatOptions.contains(_reportFormat) ||
                          _reportFormat == 'All Formats'
                      ? _reportFormat
                      : 'All Formats';

              final years = _reportYearsFrom(docs);
              final filtered = _filterSupportReports(docs, activeFormat);

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildReportFilterBar(narrow, formatOptions, activeFormat),
                  const SizedBox(height: 14),
                  Expanded(
                    child: filtered.isEmpty
                        ? EnterpriseRegistryEmptyState(
                            title: docs.isEmpty
                                ? "No completed reports available yet."
                                : _reportSearch.isNotEmpty
                                    ? "No reports found matching '$_reportSearch'"
                                    : "No reports match the current filters.",
                            subtitle:
                                "Try another year tab, or clear the search and filters.",
                            actions: [
                              if (_reportSearch.isNotEmpty)
                                OutlinedButton.icon(
                                  onPressed: () {
                                    _reportSearchController.clear();
                                    setState(() => _reportSearch = '');
                                  },
                                  icon: const Icon(Icons.clear, size: 16),
                                  label: const Text("Clear Search"),
                                ),
                              if (_reportYear != allSupportYears)
                                OutlinedButton.icon(
                                  onPressed: () => setState(
                                      () => _reportYear = allSupportYears),
                                  icon: const Icon(Icons.calendar_view_month,
                                      size: 16),
                                  label: const Text("View All Years"),
                                ),
                              if (_reportFormat != 'All Formats' ||
                                  _reportStatus != 'All Statuses')
                                OutlinedButton.icon(
                                  onPressed: () => setState(() {
                                    _reportFormat = 'All Formats';
                                    _reportStatus = 'All Statuses';
                                  }),
                                  icon:
                                      const Icon(Icons.filter_alt_off, size: 16),
                                  label: const Text("Clear Filters"),
                                ),
                            ],
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.only(bottom: 8),
                            itemCount: filtered.length,
                            separatorBuilder: (context, index) =>
                                const SizedBox(height: 12),
                            itemBuilder: (context, index) =>
                                _buildReportCard(filtered[index]),
                          ),
                  ),
                  const Divider(),
                  _buildReportFooter(narrow, filtered, years),
                  // Year tabs match the Enterprise Registry's Ethiopian years.
                  SupportYearTabBar(
                    years: years,
                    selectedYear: _reportYear,
                    showYearCount: false,
                    onYearSelected: (year) =>
                        setState(() => _reportYear = year),
                    onAddYear: () => _addReportYear(years),
                    onYearEdit: (year) => _editReportYear(year, years),
                    onYearDelete: _deleteReportYear,
                  ),
                ],
              );
            },
          ),
        ),
      ],
    ),
  );
}

Widget _buildReportFilterBar(bool narrow, List<String> formats,
    String activeFormat) {
  final statusOptions = <String>['All Statuses', ..._reportReviewStatuses];
  return Wrap(
    spacing: 12,
    runSpacing: 12,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      SizedBox(
        width: narrow ? double.infinity : 330,
        child: TextField(
          controller: _reportSearchController,
          decoration: InputDecoration(
            hintText: "Search title, enterprise, or expert...",
            hintMaxLines: 1,
            prefixIcon: const Icon(Icons.search, size: 20),
            contentPadding: const EdgeInsets.symmetric(vertical: 0),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
            suffixIcon: _reportSearch.isNotEmpty
                ? IconButton(
                    icon: const Icon(Icons.clear),
                    onPressed: () {
                      _reportSearchController.clear();
                      setState(() => _reportSearch = '');
                    })
                : null,
          ),
          onChanged: (value) =>
              setState(() => _reportSearch = value.toLowerCase()),
        ),
      ),
      SizedBox(
        width: narrow ? double.infinity : 220,
        child: DropdownButtonFormField<String>(
          initialValue: activeFormat,
          isExpanded: true,
          decoration: InputDecoration(
            labelText: "Report Format",
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
          items: [
            DropdownMenuItem(
                value: 'All Formats', child: const Text("All Formats")),
            for (final format in formats)
              DropdownMenuItem(
                value: format,
                child: Text(format, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (v) => setState(() => _reportFormat = v ?? 'All Formats'),
        ),
      ),
      SizedBox(
        width: narrow ? double.infinity : 190,
        child: DropdownButtonFormField<String>(
          initialValue: _reportStatus,
          isExpanded: true,
          decoration: InputDecoration(
            labelText: "Status",
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
          items: [
            for (final status in statusOptions)
              DropdownMenuItem(value: status, child: Text(status)),
          ],
          onChanged: (v) =>
              setState(() => _reportStatus = v ?? 'All Statuses'),
        ),
      ),
    ],
  );
}

Widget _buildReportCard(DocumentSnapshot doc) {
  final data = doc.data() as Map<String, dynamic>? ?? const <String, dynamic>{};
  final status = _reportReviewStatusOf(data);
  final format = (data['reportTemplate'] ?? '').toString().trim();
  final title = (data['title'] ?? '').toString().trim();
  final enterprise =
      (data['targetEnterprise'] ?? data['enterpriseName'] ?? '')
          .toString()
          .trim();
  final year = gicReportSupportYear(data);
  final summary = _reportSummaryPreview(data);
  final bool hasSummary = !_reportTextIsPlaceholder(summary);

  return HoverCard(
    padding: EdgeInsets.zero,
    radius: 12,
    child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _showReportDetails(doc),
      child: Padding(
        padding: const EdgeInsets.all(15),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                IconBubble(
                    icon: Icons.description,
                    color: AppPalette.primary,
                    size: 42),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        enterprise.isEmpty ? "Unknown Enterprise" : enterprise,
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 16),
                      ),
                      if (title.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF475569)),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(Icons.chevron_right_rounded,
                    size: 20, color: Colors.blueGrey.shade300),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              hasSummary ? summary : "No summary notes provided.",
              maxLines: hasSummary ? 2 : 1,
              overflow: TextOverflow.ellipsis,
              style: hasSummary
                  ? TextStyle(color: Colors.grey[800], height: 1.4)
                  : const TextStyle(
                      color: Color(0xFF94A3B8),
                      fontStyle: FontStyle.italic,
                      fontSize: 12.5,
                      height: 1.4),
            ),
            const Divider(height: 20),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (format.isNotEmpty) _reportFormatChip(format),
                _reportStatusBadge(status),
                _reportMeta(Icons.person_outline, _reportExpertLabel(data)),
                _reportMeta(Icons.calendar_today, _reportDateLabel(data)),
                if (year.isNotEmpty)
                  _reportMeta(Icons.event_available_outlined, "$year ዓ.ም"),
                _reportMeta(Icons.visibility_outlined, "View details"),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

/// Muted format label shown with the report metadata (and on the details
/// dialog) so the template stays readable next to author, dates and status.
Widget _reportFormatChip(String format) {
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
    decoration: BoxDecoration(
      color: const Color(0xFF0D47A1).withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: const Color(0xFF0D47A1).withValues(alpha: 0.25)),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.assignment_outlined,
            size: 12, color: Color(0xFF0D47A1)),
        const SizedBox(width: 5),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 220),
          child: Text(
            format,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: Color(0xFF0D47A1)),
          ),
        ),
      ],
    ),
  );
}

/// True when a report field is blank or filled with placeholder wording, so the
/// card can show a muted "No summary notes provided." instead of noise.
bool _reportTextIsPlaceholder(String value) {
  final text = value.trim().toLowerCase();
  if (text.isEmpty) return true;
  const placeholders = {
    'n/a',
    'na',
    'none',
    '-',
    '--',
    'nil',
    'null',
    'no notes',
    'no summary',
    'no summary notes',
    'not provided',
    'no details',
    'no details provided',
    'pending',
  };
  return placeholders.contains(text);
}

Widget _reportMeta(IconData icon, String label) {
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 14, color: Colors.blueGrey),
      const SizedBox(width: 5),
      Text(label,
          style: const TextStyle(fontSize: 12, color: Colors.blueGrey)),
    ],
  );
}

Widget _buildReportFooter(bool narrow, List<DocumentSnapshot> filtered,
    List<String> years) {
  final String totalLabel = "Total Reports: ${filtered.length}";
  final Widget yearsChip = Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
    decoration: BoxDecoration(
      color: const Color(0xFFF1F5F9),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: const Color(0xFFE2E8F0)),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.grid_on_rounded, size: 13, color: Color(0xFF64748B)),
        const SizedBox(width: 5),
        Text(
          '${years.length} ${years.length == 1 ? 'Year' : 'Years'}',
          style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: Color(0xFF64748B)),
        ),
      ],
    ),
  );
  final Widget exportButton = TextButton.icon(
    onPressed:
        filtered.isEmpty ? null : () => _exportSupportReports(filtered),
    icon: const Icon(Icons.file_download),
    label: Text(_reportYear == allSupportYears
        ? "Export Report"
        : "Export $_reportYear Report"),
  );
  return Padding(
    padding: const EdgeInsets.only(top: 10),
    child: narrow
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(totalLabel,
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, color: Colors.blueGrey)),
              const SizedBox(height: 6),
              Row(
                children: [
                  yearsChip,
                  const Spacer(),
                  Flexible(child: exportButton),
                ],
              ),
            ],
          )
        : Row(
            children: [
              Expanded(
                child: Text(totalLabel,
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, color: Colors.blueGrey)),
              ),
              yearsChip,
              const SizedBox(width: 10),
              exportButton,
            ],
          ),
  );
}

/// All year tabs for the report set: the current Ethiopian year, the years
/// added on this screen, and every year derived from a report's recorded year /
/// submission date. Hidden years are removed.
List<String> _reportYearsFrom(Iterable<DocumentSnapshot> docs) {
  final years = <String>{
    gicCurrentSupportYear().toString(),
    ..._reportCustomYears,
  };
  for (final doc in docs) {
    final data =
        doc.data() as Map<String, dynamic>? ?? const <String, dynamic>{};
    final year = gicReportSupportYear(data);
    if (year.isNotEmpty) years.add(year);
  }
  years.removeAll(_reportDeletedYears);
  final list = years.toList()..sort((a, b) => b.compareTo(a));
  return list;
}

List<DocumentSnapshot> _filterSupportReports(
    List<DocumentSnapshot> docs, String activeFormat) {
  return docs.where((doc) {
    final data =
        doc.data() as Map<String, dynamic>? ?? const <String, dynamic>{};
    if (_reportYear != allSupportYears &&
        gicReportSupportYear(data) != _reportYear) {
      return false;
    }
    final format = (data['reportTemplate'] ?? '').toString().trim();
    if (activeFormat != 'All Formats' && format != activeFormat) return false;
    if (_reportStatus != 'All Statuses' &&
        _reportReviewStatusOf(data) != _reportStatus) {
      return false;
    }
    if (_reportSearch.isNotEmpty) {
      final haystack = [
        data['title'],
        data['targetEnterprise'],
        data['enterpriseName'],
        data['reportTemplate'],
        data['submittedBy'],
        data['expertName'],
        data['expertEmail'],
        data['submittedByEmail'],
        data['finalReport'],
        data['verifiedBy'],
      ].map((e) => (e ?? '').toString().toLowerCase()).join(' ');
      if (!haystack.contains(_reportSearch)) return false;
    }
    return true;
  }).toList();
}

Future<void> _setReportReviewStatus(
    DocumentSnapshot doc, String status) async {
  try {
    await doc.reference.update({
      'reviewStatus': status,
      'reviewedBy': FirebaseAuth.instance.currentUser?.email ?? 'Dean',
      'reviewedAt': FieldValue.serverTimestamp(),
    });
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
          content: Text("Report marked as $status."),
          behavior: SnackBarBehavior.floating),
    );
  } catch (e) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
          content: Text("Could not update the report status: $e"),
          behavior: SnackBarBehavior.floating),
    );
  }
}

Future<void> _exportSupportReports(List<DocumentSnapshot> docs) async {
  var excel = ex.Excel.createExcel();
  ex.Sheet sheetObject = excel['Field_Support_Reports'];
  excel.delete('Sheet1');

  sheetObject.appendRow([
    ex.TextCellValue("Enterprise"),
    ex.TextCellValue("Report Format"),
    ex.TextCellValue("Expert"),
    ex.TextCellValue("Submitted By"),
    ex.TextCellValue("Submission Date"),
    ex.TextCellValue("Ethiopian Year"),
    ex.TextCellValue("Review Status"),
    ex.TextCellValue("Verified By"),
    ex.TextCellValue("Location"),
    ex.TextCellValue("Report Notes"),
  ]);

  for (final doc in docs) {
    final data =
        doc.data() as Map<String, dynamic>? ?? const <String, dynamic>{};
    sheetObject.appendRow([
      ex.TextCellValue((data['targetEnterprise'] ?? "").toString()),
      ex.TextCellValue((data['reportTemplate'] ?? "").toString()),
      ex.TextCellValue((data['expertName'] ?? "").toString()),
      ex.TextCellValue((data['submittedBy'] ?? "").toString()),
      ex.TextCellValue(_reportDateLabel(data)),
      ex.TextCellValue(gicReportSupportYear(data)),
      ex.TextCellValue(_reportReviewStatusOf(data)),
      ex.TextCellValue((data['verifiedBy'] ?? "").toString()),
      ex.TextCellValue(_reportLocation(data)),
      ex.TextCellValue(_reportNotesText(data)),
    ]);
  }

  final fileBytes = excel.save();
  if (fileBytes != null) {
    await FileSaver.instance.saveFile(
      name: _reportYear == allSupportYears
          ? "GIC_Field_Support_Reports"
          : "GIC_Field_Support_Reports_$_reportYear",
      bytes: Uint8List.fromList(fileBytes),
      ext: "xlsx",
      mimeType: MimeType.microsoftExcel,
    );
  }
}

Future<void> _showReportDetails(DocumentSnapshot doc) async {
  final data = doc.data() as Map<String, dynamic>? ?? const <String, dynamic>{};
  String currentStatus = _reportReviewStatusOf(data);
  final String enterprise =
      (data['targetEnterprise'] ?? "Unknown Enterprise").toString();
  final String format = (data['reportTemplate'] ?? "").toString().trim();
  final String verifiedBy = (data['verifiedBy'] ?? "").toString().trim();
  final String year = gicReportSupportYear(data);
  final String notes = _reportNotesText(data);

  await showDialog(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        titlePadding: const EdgeInsets.fromLTRB(22, 20, 16, 0),
        title: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            IconBubble(
                icon: Icons.description,
                color: AppPalette.primary,
                size: 40),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    enterprise,
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  if (format.isNotEmpty)
                    Text(
                      "Format: $format",
                      style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF0D47A1)),
                    ),
                ],
              ),
            ),
            _reportStatusBadge(currentStatus),
          ],
        ),
        content: SizedBox(
          width: AppPalette.dialogWidth(context, max: 620),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _reportDetailRow("Enterprise", enterprise),
                _reportDetailRow(
                    "Owning Department",
                    (data['department'] ?? 'N/A')
                        .toString()
                        .trim()
                        .isEmpty
                        ? 'N/A'
                        : data['department'].toString()),
                _reportDetailRow(
                    "Sector",
                    (data['sector'] ?? 'N/A')
                        .toString()
                        .trim()
                        .isEmpty
                        ? 'N/A'
                        : data['sector'].toString()),
                _reportDetailRow(
                    "Woreda",
                    (data['woreda'] ?? 'N/A')
                        .toString()
                        .trim()
                        .isEmpty
                        ? 'N/A'
                        : data['woreda'].toString()),
                _reportDetailRow("Location", _reportLocation(data)),
                const Divider(),
                _reportDetailRow("Submitted By",
                    (data['submittedBy'] ?? 'Unknown').toString()),
                if ((data['expertName'] ?? '').toString().trim().isNotEmpty)
                  _reportDetailRow("Expert", data['expertName'].toString()),
                _reportDetailRow("Submission Date", _reportDateLabel(data)),
                _reportDetailRow(
                    "Ethiopian Year", year.isEmpty ? 'N/A' : '$year ዓ.ም'),
                _reportDetailRow("Visit Period", _reportVisitPeriod(data)),
                _reportDetailRow(
                    "Verified By", verifiedBy.isEmpty ? 'Not recorded' : verifiedBy),
                const Divider(),
                const Text("Report Notes",
                    style:
                        TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                const SizedBox(height: 6),
                if (!_deanTemplateSectionsEmpty(data))
                  ..._deanTemplateSections(data)
                else
                  Text(
                    notes.isEmpty ? 'No details provided.' : notes,
                    style: const TextStyle(fontSize: 13, height: 1.5),
                  ),
                const Divider(),
                const Text("Review Status",
                    style:
                        TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final status in _reportReviewStatuses)
                      ChoiceChip(
                        selected: currentStatus == status,
                        label: Text(status,
                            style: const TextStyle(fontSize: 12)),
                        onSelected: (_) async {
                          await _setReportReviewStatus(doc, status);
                          if (dialogContext.mounted) {
                            setDialogState(() => currentStatus = status);
                          }
                        },
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text("Close"),
          ),
        ],
      ),
    ),
  );
}

Widget _reportDetailRow(String label, String value) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 140,
          child: Text(label,
              style: const TextStyle(color: Colors.blueGrey, fontSize: 13)),
        ),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    ),
  );
}

// ==================== EXPERT VISIT PLAN REVIEW (DEAN APPROVAL WORKFLOW) ====================
Widget _buildPlanReviewView() {
  final bool narrow = MediaQuery.sizeOf(context).width < 700;
  return Container(
    margin: EdgeInsets.all(narrow ? 12 : 30),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Header
        Row(
          children: [
            const Icon(Icons.fact_check_outlined, color: Color(0xFF0D47A1), size: 30),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text("Expert Visit Plan Review",
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: Color(0xFF1E293B))),
                Text("Review and approve enterprise visit plans submitted by experts",
                    style: TextStyle(color: Colors.blueGrey.shade400, fontSize: 13)),
              ],
            ),
          ],
        ),
        const SizedBox(height: 20),

        // Status-filtered list (filters client-side to avoid composite index requirements)
        Expanded(
          child: StreamBuilder<QuerySnapshot>(
            stream: FirebaseFirestore.instance
                .collection('expert_plans')
                .orderBy('timestamp', descending: true)
                .snapshots(),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return Center(child: Text("Error loading plans: ${snapshot.error}"));
              }

              final allDocs = snapshot.data?.docs ?? [];

              // Count plans per status for the filter chips
              int countFor(String status) {
                if (status == 'All') return allDocs.length;
                if (status == 'Pending Dean Review') {
                  return allDocs
                      .where((d) =>
                          docStr(d, 'status') == 'Pending Dean Review' ||
                          docStr(d, 'status') == 'Pending' ||
                          docStr(d, 'status') == 'Approved by Dept Head')
                      .length;
                }
                return allDocs.where((d) => docStr(d, 'status') == status).length;
              }

              // Apply the selected filter
              final filtered = allDocs.where((doc) {
                final s = (doc.data() as Map<String, dynamic>?)?['status'] ?? '';
                if (_planStatusFilter == 'All') return true;
                if (_planStatusFilter == 'Pending Dean Review') {
                  return s == 'Pending Dean Review' ||
                      s == 'Pending' ||
                      s == 'Approved by Dept Head';
                }
                return s == _planStatusFilter;
              }).toList();

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      _planFilterChip('All', countFor('All')),
                      _planFilterChip('Pending Dean Review', countFor('Pending Dean Review')),
                      _planFilterChip('Approved by Dept Head', countFor('Approved by Dept Head')),
                      _planFilterChip('Approved', countFor('Approved')),
                      _planFilterChip('Needs Revision', countFor('Needs Revision')),
                      _planFilterChip('Revision Requested', countFor('Revision Requested')),
                      _planFilterChip('Rejected', countFor('Rejected')),
                      _planFilterChip('Completed', countFor('Completed')),
                    ],
                  ),
                  const SizedBox(height: 20),

                  Expanded(
                    child: filtered.isEmpty
                        ? Center(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.inbox_outlined, size: 60, color: Colors.grey.shade400),
                                const SizedBox(height: 10),
                                Text("No plans with status '$_planStatusFilter'.",
                                    style: TextStyle(color: Colors.grey.shade600, fontSize: 15)),
                              ],
                            ),
                          )
                        : ListView.separated(
                            itemCount: filtered.length,
                            separatorBuilder: (context, index) => const SizedBox(height: 14),
                            itemBuilder: (context, index) {
                              final doc = filtered[index];
                              final data = doc.data() as Map<String, dynamic>;
                              return _buildPlanReviewCard(doc, data);
                            },
                          ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    ),
  );
}

// Filter chip for the plan review tabs
Widget _planFilterChip(String label, int count) {
  final bool selected = _planStatusFilter == label;
  return ChoiceChip(
    label: Text("$label ($count)"),
    selected: selected,
    onSelected: (_) => setState(() => _planStatusFilter = label),
    selectedColor: AppPalette.primary,
    labelStyle: TextStyle(
      color: selected ? Colors.white : Colors.blueGrey,
      fontWeight: FontWeight.w600,
      fontSize: 13,
    ),
    backgroundColor: Colors.white,
    side: BorderSide(color: selected ? AppPalette.primary : Colors.grey.shade300),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    showCheckmark: false,
  );
}

// One plan card in the dean review list
Widget _buildPlanReviewCard(DocumentSnapshot doc, Map<String, dynamic> data) {
  final String status = data['status'] ?? 'Pending Dean Review';
  final Color statusColor = _planStatusColor(status);
  final bool reviewable = status == 'Pending Dean Review' ||
      status == 'Pending' ||
      status == 'Approved by Dept Head' ||
      status == 'Revision Requested';
  final deptComments = data['deptHeadComments'];
  final planTasks = _parsePlanTasks(data['tasks'] ?? data['description']);

  // Safe submitted-date formatting
  String displayDate = "—";
  final rawDate = data['timestamp'];
  if (rawDate is Timestamp) {
    final dt = rawDate.toDate();
    displayDate = "${dt.day}/${dt.month}/${dt.year}";
  } else if (rawDate is String) {
    displayDate = rawDate;
  }

  return HoverCard(
    padding: const EdgeInsets.all(20),
    radius: 14,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Header: enterprise + expert + status badge
        Row(
          children: [              IconBubble(icon: Icons.business, color: AppPalette.primary, size: 44),
              const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(data['targetEnterprise'] ?? 'Unknown Enterprise',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  Text(
                    "${data['expertName'] ?? data['submittedBy'] ?? 'Expert'}${data['department'] != null ? ' · ${data['department']}' : ''}",
                    style: TextStyle(color: Colors.grey.shade600, fontSize: 12),
                  ),
                ],
              ),
            ),
            _planStatusBadge(status, statusColor),
          ],
        ),
        const Divider(height: 24),

        // Key details
        _planInfoRow(Icons.location_on_outlined, "Target Location", data['location'] ?? 'N/A'),
        _planInfoRow(Icons.calendar_month_outlined, "Visit Dates",
            "${data['startDate'] ?? 'N/A'}  →  ${data['endDate'] ?? 'N/A'}"),
        const SizedBox(height: 12),

        // Planned tasks / objectives list
        const Text("Planned Tasks / Objectives",
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
        const SizedBox(height: 6),
        if (planTasks.isEmpty)
          const Text("No tasks listed.",
              style: TextStyle(fontSize: 13, color: Colors.blueGrey))
        else
          ...planTasks.map(
            (t) => Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.check_circle_outline, size: 16, color: Colors.blueAccent),
                  const SizedBox(width: 6),
                  Expanded(child: Text(t, style: const TextStyle(fontSize: 13))),
                ],
              ),
            ),
          ),
        const SizedBox(height: 12),

        // Expected outcomes
        if ((data['expectedOutcomes'] ?? '').toString().isNotEmpty) ...[
          const Text("Expected Outcomes", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
          const SizedBox(height: 6),
          Text(data['expectedOutcomes'].toString(),
              style: TextStyle(color: Colors.green.shade800, fontSize: 13)),
          const SizedBox(height: 12),
        ],

        // Show prior dean feedback if the plan was sent back
        if ((data['revisionFeedback'] ?? '').toString().isNotEmpty) ...[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.orange.shade50,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.orange.shade200),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.feedback_outlined, size: 18, color: Colors.orange.shade800),
                const SizedBox(width: 8),
                Expanded(
                  child: Text("Previous feedback: ${data['revisionFeedback']}",
                      style: TextStyle(color: Colors.orange.shade900, fontSize: 13)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],

        // Show the Department Head's decision/comment (approve / revision / reject)
        if ((data['deptHeadFeedback'] ?? '').toString().isNotEmpty) ...[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: status == 'Rejected'
                  ? Colors.red.shade50
                  : status == 'Needs Revision'
                      ? Colors.orange.shade50
                      : Colors.teal.shade50,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: status == 'Rejected'
                    ? Colors.red.shade200
                    : status == 'Needs Revision'
                        ? Colors.orange.shade200
                        : Colors.teal.shade200,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  status == 'Rejected'
                      ? Icons.block
                      : status == 'Needs Revision'
                          ? Icons.edit_note
                          : Icons.verified_user_outlined,
                  size: 18,
                  color: status == 'Rejected'
                      ? Colors.red.shade800
                      : status == 'Needs Revision'
                          ? Colors.orange.shade800
                          : Colors.teal.shade800,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    status == 'Approved by Dept Head'
                        ? "Department Head approved: ${data['deptHeadFeedback']}"
                        : "Department Head: ${data['deptHeadFeedback']}",
                    style: TextStyle(
                        color: status == 'Rejected'
                            ? Colors.red.shade900
                            : status == 'Needs Revision'
                                ? Colors.orange.shade900
                                : Colors.teal.shade900,
                        fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],

        // Department Head feedback/comments on the plan
        if (deptComments is List && deptComments.isNotEmpty) ...[
          const SizedBox(height: 12),
          const Text("Department Head Feedback",
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
          const SizedBox(height: 6),
          ...deptComments.map<Widget>((raw) {
            final c = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
            return Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.comment_outlined, size: 16, color: Color(0xFF3730A3)),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      "${c['byName'] ?? c['by'] ?? 'Department Head'}: ${c['text'] ?? ''}",
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                ],
              ),
            );
          }),
        ],

        // On-site task progress for in-progress visits
        if (status == 'In Progress') ...[
          const SizedBox(height: 12),
          ..._deanTaskProgress(data),
        ],

        // Completed report summary
        if (status == 'Completed') ...[
          const SizedBox(height: 12),
          if ((data['reportTemplate'] ?? '').toString().isNotEmpty) ...[
            Row(
              children: [
                const Icon(Icons.description_outlined, size: 16, color: Color(0xFF0D47A1)),
                const SizedBox(width: 6),
                Text(
                  "Format: ${data['reportTemplate']}",
                  style: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF0D47A1)),
                ),
              ],
            ),
            const SizedBox(height: 8),
          ],
          const Text("Final Report Summary",
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
          const SizedBox(height: 6),
          if (!_deanTemplateSectionsEmpty(data))
            ..._deanTemplateSections(data)
          else if ((data['finalReport'] ?? '').toString().isNotEmpty)
            Text(data['finalReport'].toString(),
                style: const TextStyle(fontSize: 13, height: 1.4))
          else ...[
            if ((data['tasksPerformed'] ?? '').toString().isNotEmpty)
              Text("Tasks performed: ${data['tasksPerformed']}",
                  style: const TextStyle(fontSize: 13)),
            if ((data['challenges'] ?? '').toString().isNotEmpty)
              Text("Challenges: ${data['challenges']}", style: const TextStyle(fontSize: 13)),
            if ((data['solutionsProvided'] ?? '').toString().isNotEmpty)
              Text("Solutions: ${data['solutionsProvided']}", style: const TextStyle(fontSize: 13)),
          ],
        ],

        // Footer: submitted date
        Row(
          children: [
            const Icon(Icons.schedule, size: 14, color: Colors.blueGrey),
            const SizedBox(width: 5),
            Text("Submitted: $displayDate",
                style: const TextStyle(fontSize: 12, color: Colors.blueGrey)),
          ],
        ),
        const SizedBox(height: 16),

        // Action buttons (only for plans that still need a decision)
        if (reviewable)
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _requestPlanRevision(doc, data),
                  icon: const Icon(Icons.edit_note),
                  label: const Text("Request Revision"),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.orange.shade800,
                    side: BorderSide(color: Colors.orange.shade300),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: GradientButton(
                  label: "Approve Plan",
                  icon: Icons.thumb_up_alt_outlined,
                  height: 48,
                  fontSize: 13,
                  colors: AppPalette.successGradient,
                  onPressed: () => _approvePlan(doc),
                ),
              ),
            ],
          ),
      ],
    ),
  );
}

// Approve a plan — updates the status in Firestore so the expert sees it immediately
Future<void> _approvePlan(DocumentSnapshot doc) async {
  try {
    await doc.reference.update({
      'status': 'Approved',
      'reviewedBy': FirebaseAuth.instance.currentUser?.email ?? 'Dean',
      'reviewedAt': FieldValue.serverTimestamp(),
    });
    final planData = doc.data() as Map<String, dynamic>?;
    final expert = (planData?['submittedBy'] ?? '').toString();
    if (expert.isNotEmpty) {
      await pushNotification(
        title: 'Visit Plan Approved',
        message:
            'Your visit plan for ${planData?['targetEnterprise'] ?? 'the enterprise'} has been approved. You can start the visit.',
        userId: expert,
        type: 'plan_approved',
      );
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text("Plan approved! The expert can now begin the visit.")),
    );
  } catch (e) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text("Approval failed: $e")),
      );
    }
  }
}

// Request revision — optional feedback is saved with the plan
void _requestPlanRevision(DocumentSnapshot doc, Map<String, dynamic> data) {
  final feedbackController = TextEditingController();
  showDialog(
    context: context,
    builder: (dialogContext) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: const Text("Request Revision", textAlign: TextAlign.center),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("Send this plan back to ${data['expertName'] ?? 'the expert'} for changes.",
              style: const TextStyle(fontSize: 13, color: Colors.blueGrey)),
          const SizedBox(height: 15),
          TextField(
            controller: feedbackController,
            maxLines: 3,
            decoration: appInputDecoration(
              label: "Feedback (optional)",
              hint: "e.g., Please add more detail on the expected outcomes",
              icon: Icons.feedback_outlined,
              alignLabel: true,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text("Cancel", style: TextStyle(color: Colors.grey)),
        ),
        GradientButton(
          label: "Send Revision Request",
          icon: Icons.edit_note,
          width: 210,
          height: 46,
          fontSize: 13,
          colors: const [Color(0xFFF97316), Color(0xFFEA580C)],
          onPressed: () async {
            final feedback = feedbackController.text.trim();
            await doc.reference.update({
              'status': 'Revision Requested',
              'revisionFeedback': feedback.isEmpty ? FieldValue.delete() : feedback,
              'reviewedBy': FirebaseAuth.instance.currentUser?.email ?? 'Dean',
              'reviewedAt': FieldValue.serverTimestamp(),
            });
            final expert = (data['submittedBy'] ?? '').toString();
            if (expert.isNotEmpty) {
              await pushNotification(
                title: 'Revision Requested',
                message:
                    'Your visit plan for ${data['targetEnterprise'] ?? 'the enterprise'} needs revision. Please update and resubmit.',
                userId: expert,
                type: 'revision',
              );
            }
            if (dialogContext.mounted) Navigator.pop(dialogContext);
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text("Revision requested. The expert can see it in their dashboard.")),
            );
          },
        ),
      ],
    ),
  );
}

// Small labeled detail row used inside plan review cards
Widget _planInfoRow(IconData icon, String label, String value) {
  return Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: Colors.blueGrey),
        const SizedBox(width: 8),
        Text("$label:  ", style: TextStyle(color: Colors.blueGrey.shade400, fontSize: 13)),
        Expanded(
          child: Text(value, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
        ),
      ],
    ),
  );
}

// Status badge pill
Widget _planStatusBadge(String status, Color color) {
  return StatusChip(status, color: color);
}

// Status → color mapping for the review workflow
Color _planStatusColor(String status) {
  switch (status) {
    case 'Approved':
      return Colors.green;
    case 'Approved by Dept Head':
      return Colors.teal;
    case 'Needs Revision':
      return Colors.orange;
    case 'Revision Requested':
      return Colors.redAccent;
    case 'Rejected':
      return Colors.redAccent;
    case 'Completed':
      return Colors.blue;
    case 'In Progress':
      return Colors.orange;
    default:
      return Colors.orange; // Pending Dean Review / legacy Pending
  }
}

// Split the tasks field into a readable list (newline first, then commas)
List<String> _parsePlanTasks(String? raw) {
  if (raw == null || raw.trim().isEmpty) return [];
  final lines = raw.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
  if (lines.length > 1) return lines;
  return raw.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
}

// On-site task checklist progress shown to the Dean for in-progress visits
List<Widget> _deanTaskProgress(Map<String, dynamic> data) {
  final tasks = _parsePlanTasks(data['tasks'] ?? data['description'] ?? '');
  final checklistRaw = data['taskChecklist'];
  final checklist =
      checklistRaw is Map ? Map<String, dynamic>.from(checklistRaw) : <String, dynamic>{};
  int done = checklist.values.where((v) => v == true).length;
  return [
    const Text("On-Site Task Checklist",
        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
    const SizedBox(height: 6),
    if (tasks.isEmpty)
      const Text("No tasks on this plan yet.",
          style: TextStyle(fontSize: 12, color: Colors.blueGrey))
    else ...[
      Row(
        children: [
          Text("$done of ${tasks.length} tasks completed",
              style: const TextStyle(fontSize: 12, color: Colors.blueGrey)),
        ],
      ),
      const SizedBox(height: 6),
      LinearProgressIndicator(
        value: done / tasks.length,
        backgroundColor: Colors.grey.shade200,
        color: Colors.green,
      ),
      const SizedBox(height: 8),
      for (int i = 0; i < tasks.length; i++)
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                checklist['$i'] == true ? Icons.check_circle : Icons.radio_button_unchecked,
                size: 16,
                color: checklist['$i'] == true ? Colors.green : Colors.blueGrey,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  tasks[i],
                  style: TextStyle(
                    fontSize: 13,
                    decoration: checklist['$i'] == true ? TextDecoration.lineThrough : null,
                  ),
                ),
              ),
            ],
          ),
        ),
    ],
  ];
}

// Render structured template sections with formatted headers (new reports)
List<Widget> _deanTemplateSections(Map<String, dynamic> data) {
  final raw = data['templateSections'];
  if (raw is! Map || raw.isEmpty) return const [];
  final entries = raw.entries
      .where((e) => (e.value ?? '').toString().trim().isNotEmpty)
      .toList();
  if (entries.isEmpty) return const [];
  return [
    for (final e in entries)
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(e.key,
                style: const TextStyle(
                    fontSize: 13, fontWeight: FontWeight.bold, color: Color(0xFF0D47A1))),
            const SizedBox(height: 4),
            Text((e.value ?? '').toString().trim(),
                style: const TextStyle(fontSize: 13, height: 1.5)),
          ],
        ),
      ),
  ];
}

// True when the report has no structured template sections (legacy report)
bool _deanTemplateSectionsEmpty(Map<String, dynamic> data) {
  final raw = data['templateSections'];
  return raw is! Map || raw.isEmpty;
}

Widget _buildOverview() {
  return StreamBuilder<QuerySnapshot>(
    stream: FirebaseFirestore.instance.collection('enterprises').snapshots(),
    builder: (context, entSnapshot) {
      return StreamBuilder<QuerySnapshot>(
        stream: FirebaseFirestore.instance.collection('expert_plans').snapshots(),
        builder: (context, planSnapshot) {
          
          if (entSnapshot.connectionState == ConnectionState.waiting || 
              planSnapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          final allEntDocs = entSnapshot.data?.docs ?? [];
          final allPlanDocs = planSnapshot.data?.docs ?? [];

          // Keep the selected year valid when records are added or removed.
          final years = _overviewYears(allEntDocs, allPlanDocs);
          final selectedYear =
              years.contains(_overviewYear) ? _overviewYear : allSupportYears;

          final entDocs = _filterOverviewByYear(allEntDocs, selectedYear);
          final planDocs = _filterOverviewByYear(allPlanDocs, selectedYear);
          final bool noDataForYear = selectedYear != allSupportYears &&
              entDocs.isEmpty &&
              planDocs.isEmpty;

          final bool narrow = MediaQuery.sizeOf(context).width < 700;
          return SingleChildScrollView(
            padding: EdgeInsets.all(narrow ? 12 : 30),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildOverviewHeader(years, selectedYear, narrow),
                const SizedBox(height: 20),

                if (noDataForYear)
                  _buildOverviewEmptyYear(selectedYear)
                else ...[
                  // SECTION 1: THE TOP CARDS
                  _buildSummaryRow(entDocs, planDocs, narrow),
                  const SizedBox(height: 30),
                  // SECTION 2: THE GRAPHS
                  _buildDetailedAnalytics(entDocs, planDocs),
                  const SizedBox(height: 30),
                  // SECTION 3: PLAN STATUS + DEPARTMENT ANALYTICS
                  _buildPlanStatusAnalytics(entDocs, planDocs),
                ],
              ],
            ),
          );
        },
      );
    },
  );
}  

// Header row for System Overview: title, filter hint and the year selector.
// Stacks vertically on narrow screens so nothing overflows.
Widget _buildOverviewHeader(
    List<String> years, String selectedYear, bool narrow) {
  final Widget title = Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text("System Overview",
          style: TextStyle(
              fontSize: narrow ? 22 : 26, fontWeight: FontWeight.bold)),
      const SizedBox(height: 4),
      Text(
        selectedYear == allSupportYears
            ? 'Showing all support years'
            : 'Filtered to support year $selectedYear',
        style: const TextStyle(fontSize: 12.5, color: AppPalette.textMuted),
      ),
    ],
  );
  final Widget selector = _buildOverviewYearSelector(years, selectedYear);
  if (narrow) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [title, const SizedBox(height: 12), selector],
    );
  }
  return Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(child: title),
      const SizedBox(width: 16),
      selector,
    ],
  );
}

// Clean dropdown used to filter the whole System Overview by support year.
Widget _buildOverviewYearSelector(List<String> years, String selectedYear) {
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: AppPalette.border),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.calendar_month_rounded,
            size: 18, color: AppPalette.primary),
        const SizedBox(width: 8),
        const Text('Year',
            style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: AppPalette.textSecondary)),
        const SizedBox(width: 6),
        DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            value: selectedYear,
            isDense: true,
            style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppPalette.textPrimary),
            items: [
              for (final year in <String>[allSupportYears, ...years])
                DropdownMenuItem<String>(
                  value: year,
                  child: Text(year == allSupportYears ? 'All Years' : year),
                ),
            ],
            onChanged: (value) {
              if (value == null || value == _overviewYear) return;
              setState(() => _overviewYear = value);
            },
          ),
        ),
      ],
    ),
  );
}

// Shown when the selected year has no enterprise or plan records.
Widget _buildOverviewEmptyYear(String year) {
  return Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 40),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(15),
      border: Border.all(color: AppPalette.border),
    ),
    child: Column(
      children: [
        Icon(Icons.event_busy_rounded,
            size: 48, color: Colors.grey.shade400),
        const SizedBox(height: 12),
        Text('No records for $year',
            style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: AppPalette.textPrimary)),
        const SizedBox(height: 6),
        const Text(
          'Select another year or "All Years" to see the system metrics.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13, color: AppPalette.textMuted),
        ),
      ],
    ),
  );
}

/// Every year present in the loaded enterprise and plan records, newest first.
List<String> _overviewYears(List<QueryDocumentSnapshot> entDocs,
    List<QueryDocumentSnapshot> planDocs) {
  final years = <String>{};
  for (final doc in <QueryDocumentSnapshot>[...entDocs, ...planDocs]) {
    final year = _overviewYearOf(doc.data() as Map<String, dynamic>?);
    if (year.isNotEmpty) years.add(year);
  }
  return years.toList()..sort((a, b) => b.compareTo(a));
}

List<QueryDocumentSnapshot> _filterOverviewByYear(
    List<QueryDocumentSnapshot> docs, String year) {
  if (year == allSupportYears) return docs;
  return docs
      .where((doc) =>
          _overviewYearOf(doc.data() as Map<String, dynamic>?) == year)
      .toList();
}

/// The year a record belongs to: an explicit `supportYear`, `year` or
/// `fiscalYear` when present, otherwise the year of `createdAt`/`timestamp`.
/// Records with no usable year return an empty string and are never counted
/// under a specific year (they still appear under "All Years").
String _overviewYearOf(Map<String, dynamic>? data) {
  if (data == null) return '';
  for (final key in const ['supportYear', 'year', 'fiscalYear']) {
    final raw = (data[key] ?? '').toString().trim();
    if (raw.isEmpty) continue;
    final match = RegExp(r'\d{4}').firstMatch(raw);
    return match?.group(0) ?? raw;
  }
  final raw = data['createdAt'] ?? data['timestamp'];
  DateTime? date;
  if (raw is Timestamp) {
    date = raw.toDate();
  } else if (raw is DateTime) {
    date = raw;
  } else if (raw != null) {
    date = DateTime.tryParse(raw.toString());
  }
  return date?.year.toString() ?? '';
}

Widget _buildSummaryRow(List<QueryDocumentSnapshot> entDocs, List<QueryDocumentSnapshot> planDocs, [bool narrow = false]) {
  int totalEnts = entDocs.length;
  int completed = planDocs.where((d) => docStr(d, 'status') == 'Completed').length;
  int activeStaff = planDocs
      .where((d) => docStr(d, 'status') == 'In Progress')
      .map((d) => (d.data() as Map<String, dynamic>?)?['expertName'] ?? 'Unknown')
      .toSet()
      .length;

  final cards = [
    _kpiCard("Total Enterprises", totalEnts.toString(), Icons.business, Colors.blue),
    _kpiCard("Tech Transfers", completed.toString(), Icons.bolt, Colors.orange),
    _kpiCard("Active Staff", activeStaff.toString(), Icons.person_pin_circle, Colors.green),
  ];

  if (narrow) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (int i = 0; i < cards.length; i++) ...[
          cards[i],
          if (i < cards.length - 1) const SizedBox(height: 12),
        ],
      ],
    );
  }
  return Row(
    children: [
      Expanded(child: cards[0]),
      const SizedBox(width: 20),
      Expanded(child: cards[1]),
      const SizedBox(width: 20),
      Expanded(child: cards[2]),
    ],
  );
}
Widget _buildDetailedAnalytics(List<QueryDocumentSnapshot> entDocs, List<QueryDocumentSnapshot> planDocs) {
  final bool narrow = MediaQuery.sizeOf(context).width < 700;
  final woredaCard = _chartContainer("Enterprises by Woreda", _buildWoredaBarChart(entDocs));
  final sectorCard = _chartContainer("Industry Sectors", _buildSectorPieChart(entDocs));
  if (narrow) {
    return Column(
      children: [
        woredaCard,
        const SizedBox(height: 20),
        sectorCard,
      ],
    );
  }
  return Row(
    children: [
      Expanded(child: woredaCard),
      const SizedBox(width: 20),
      Expanded(child: sectorCard),
    ],
  );
}

// Plan Status donut + Enterprise-by-department bar chart (live overview)
Widget _buildPlanStatusAnalytics(List<QueryDocumentSnapshot> entDocs, List<QueryDocumentSnapshot> planDocs) {
  // 1. Group plan statuses into the workflow buckets shown to stakeholders
  final buckets = <String, int>{
    'Approved': 0,
    'Pending Review': 0,
    'Revisions': 0,
    'In Progress': 0,
    'Completed': 0,
    'Rejected': 0,
  };
  for (final d in planDocs) {
    final s = docStr(d, 'status');
    if (s == 'Approved') {
      buckets['Approved'] = buckets['Approved']! + 1;
    } else if (s == 'Approved by Dept Head' ||
        s == 'Pending Dean Review' ||
        s == 'Pending') {
      buckets['Pending Review'] = buckets['Pending Review']! + 1;
    } else if (s == 'Needs Revision' || s == 'Revision Requested') {
      buckets['Revisions'] = buckets['Revisions']! + 1;
    } else if (s == 'In Progress') {
      buckets['In Progress'] = buckets['In Progress']! + 1;
    } else if (s == 'Completed') {
      buckets['Completed'] = buckets['Completed']! + 1;
    } else if (s == 'Rejected') {
      buckets['Rejected'] = buckets['Rejected']! + 1;
    }
  }
  final donutData = buckets.entries
      .where((e) => e.value > 0)
      .map((e) => ChartData(e.key, e.value.toDouble()))
      .toList();

  // 2. Group enterprises by owning department
  final deptCounts = <String, int>{};
  for (final d in entDocs) {
    final dept = normDept(docStr(d, 'department'));
    final key = dept.isEmpty ? 'Other' : dept;
    deptCounts[key] = (deptCounts[key] ?? 0) + 1;
  }
  final barData = deptCounts.entries
      .map((e) => ChartData(e.key, e.value.toDouble()))
      .toList();

  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Text("Plan Status & Department Analytics",
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppPalette.textPrimary)),
      const SizedBox(height: 15),
      Builder(builder: (context) {
        final bool narrow = MediaQuery.sizeOf(context).width < 700;
        final planCard = _chartContainer("Plan Statuses", _buildPlanStatusDonut(donutData));
        final deptCard = _chartContainer("Enterprises by Department", _buildDepartmentBarChart(barData));
        if (narrow) {
          return Column(
            children: [
              planCard,
              const SizedBox(height: 20),
              deptCard,
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: planCard),
            const SizedBox(width: 20),
            Expanded(child: deptCard),
          ],
        );
      }),
    ],
  );
}

Widget _buildPlanStatusDonut(List<ChartData> data) {
  const colors = <String, Color>{
    'Approved': Color(0xFF16A34A),
    'Pending Review': Color(0xFFD97706),
    'Revisions': Color(0xFFEA580C),
    'In Progress': Color(0xFF2563EB),
    'Completed': Color(0xFF7C3AED),
    'Rejected': Color(0xFFDC2626),
  };
  return SfCircularChart(
    legend: const Legend(isVisible: true, position: LegendPosition.bottom, overflowMode: LegendItemOverflowMode.wrap),
    tooltipBehavior: TooltipBehavior(enable: true),
    series: <CircularSeries>[
      DoughnutSeries<ChartData, String>(
        dataSource: data,
        xValueMapper: (ChartData d, _) => d.category,
        yValueMapper: (ChartData d, _) => d.value,
        pointColorMapper: (ChartData d, _) =>
            colors[d.category] ?? const Color(0xFF64748B),
        dataLabelSettings: const DataLabelSettings(isVisible: true),
        radius: '80%',
        innerRadius: '58%',
      ),
    ],
  );
}

Widget _buildDepartmentBarChart(List<ChartData> data) {
  return SfCartesianChart(
    primaryXAxis: const CategoryAxis(),
    tooltipBehavior: TooltipBehavior(enable: true),
    series: <CartesianSeries>[
      ColumnSeries<ChartData, String>(
        dataSource: data,
        xValueMapper: (ChartData d, _) => d.category,
        yValueMapper: (ChartData d, _) => d.value,
        color: AppPalette.primary,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(6)),
        dataLabelSettings: const DataLabelSettings(isVisible: true),
      ),
    ],
  );
}

Widget _buildSectorPieChart(List<QueryDocumentSnapshot> docs) {
  // 1. Group data by Sector
  Map<String, int> sectors = {};
  for (var doc in docs) {
    String sector = (doc.data() as Map<String, dynamic>?)?['sector']?.toString() ?? 'Other';
    sectors[sector] = (sectors[sector] ?? 0) + 1;
  }

  // 2. Convert to list
  List<ChartData> data = sectors.entries
      .map((e) => ChartData(e.key, e.value.toDouble()))
      .toList();

  // 3. The Chart
  return SfCircularChart( // <--- TRY CHANGING SfPieChart TO SfCircularChart
    legend: const Legend(
      isVisible: true,
      position: LegendPosition.bottom,
      overflowMode: LegendItemOverflowMode.wrap,
      textStyle: TextStyle(fontSize: 11),
    ),
    series: <CircularSeries>[ 
      PieSeries<ChartData, String>(
        dataSource: data,
        xValueMapper: (ChartData d, _) => d.category,
        yValueMapper: (ChartData d, _) => d.value,
        dataLabelSettings: const DataLabelSettings(isVisible: true),
      )
    ],
  );
}
//staf managment 
Widget _buildStaffManagement() {
  final bool staffNarrow = MediaQuery.sizeOf(context).width < 700;
  return Container(
    margin: EdgeInsets.all(staffNarrow ? 12 : 30),
    padding: EdgeInsets.all(staffNarrow ? 12 : 25),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(15),
      border: Border.all(color: AppPalette.border),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.05),
          blurRadius: 10,
          offset: const Offset(0, 5),
        ),
      ],
    ),
    child: StreamBuilder<QuerySnapshot>(
      stream: _staffUsersStream,
      builder: (context, userSnapshot) {
        return StreamBuilder<QuerySnapshot>(
          stream: _staffPlansStream,
          builder: (context, planSnapshot) {
            if (userSnapshot.hasError || planSnapshot.hasError) {
              return Center(
                child: Text(
                  "Could not load staff data right now.",
                  style: TextStyle(color: AppPalette.textMuted),
                ),
              );
            }
            if (!userSnapshot.hasData || !planSnapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final users = userSnapshot.data!.docs;
            final plans = planSnapshot.data!.docs;
            return SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildStaffHeader(),
                  const SizedBox(height: 18),
                  _buildStaffKpiRow(users, plans),
                  const SizedBox(height: 26),
                  _buildStaffSectionHeading(
                    "Current Field Activities",
                    "Live check-ins from staff on active enterprise visits",
                    Icons.sensors_rounded,
                  ),
                  const SizedBox(height: 12),
                  _buildLiveActivityCards(users, plans),
                  const SizedBox(height: 26),
                  _buildStaffSectionHeading(
                    "Staff Directory",
                    "${users.length} account${users.length == 1 ? '' : 's'} · search, filter and manage college staff",
                    Icons.badge_outlined,
                  ),
                  const SizedBox(height: 12),
                  _buildStaffFilterBar(users),
                  const SizedBox(height: 14),
                  _buildStaffDirectory(users, plans),
                ],
              ),
            );
          },
        );
      },
    ),
  );
}

Widget _buildStaffHeader() {
  final titles = Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          const Icon(Icons.groups_2_rounded,
              color: AppPalette.primary, size: 26),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              "Staff & Field Operations",
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w800,
                color: AppPalette.textPrimary,
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 4),
      const Text(
        "Manage college experts, departments, and live field check-ins",
        style: TextStyle(fontSize: 13, color: AppPalette.textMuted),
      ),
    ],
  );
  final button = GradientButton(
    label: "Add New Staff / User",
    icon: Icons.person_add_alt_1_rounded,
    width: 210,
    height: 46,
    fontSize: 13,
    onPressed: () => _showAddStaffDialog(context),
  );
  return LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth < 640) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            titles,
            const SizedBox(height: 14),
            Align(alignment: Alignment.centerRight, child: button),
          ],
        );
      }
      return Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(child: titles),
          const SizedBox(width: 16),
          button,
        ],
      );
    },
  );
}

Widget _buildStaffSectionHeading(String title, String subtitle, IconData icon) {
  return Row(
    children: [
      Icon(icon, size: 18, color: AppPalette.primary),
      const SizedBox(width: 8),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: AppPalette.textPrimary,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              style: const TextStyle(
                  fontSize: 12, color: AppPalette.textMuted),
            ),
          ],
        ),
      ),
    ],
  );
}

Widget _buildStaffKpiRow(
    List<QueryDocumentSnapshot> users, List<QueryDocumentSnapshot> plans) {
  final int activeInField =
      plans.where((plan) => docStr(plan, 'status') == 'In Progress').length;

  final Set<String> assignedIds = <String>{};
  for (final user in users) {
    for (final plan in _staffAssignedPlans(user, plans)) {
      assignedIds.add(plan.id);
    }
  }

  final departments = users
      .map((user) =>
          _staffDepartmentOf(user.data() as Map<String, dynamic>? ?? const {}))
      .toSet()
      .toList()
    ..sort();

  final cards = <Widget>[
    _staffKpiCard("Total Staff", "${users.length}", "Directory accounts",
        Icons.groups_rounded, AppPalette.primary),
    _staffKpiCard(
        "Active in Field",
        "$activeInField",
        activeInField == 0 ? "No live check-ins" : "Visits in progress",
        Icons.person_pin_circle_rounded,
        const Color(0xFF16A34A)),
    _staffKpiCard("Total Assigned Tasks", "${assignedIds.length}",
        "Across all staff", Icons.assignment_turned_in_rounded,
        const Color(0xFF7C3AED)),
    _staffKpiCard(
        "Departments",
        "${departments.length}",
        departments.isEmpty
            ? "No departments yet"
            : departments.take(2).join(' · ') +
                (departments.length > 2 ? ' …' : ''),
        Icons.account_tree_rounded,
        const Color(0xFFD97706)),
  ];

  return LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth < 640) {
        return Column(
          children: [
            for (int i = 0; i < cards.length; i++) ...[
              if (i > 0) const SizedBox(height: 12),
              cards[i],
            ],
          ],
        );
      }
      if (constraints.maxWidth < 980) {
        return Column(
          children: [
            Row(children: [
              Expanded(child: cards[0]),
              const SizedBox(width: 12),
              Expanded(child: cards[1]),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: cards[2]),
              const SizedBox(width: 12),
              Expanded(child: cards[3]),
            ]),
          ],
        );
      }
      return Row(
        children: [
          Expanded(child: cards[0]),
          const SizedBox(width: 12),
          Expanded(child: cards[1]),
          const SizedBox(width: 12),
          Expanded(child: cards[2]),
          const SizedBox(width: 12),
          Expanded(child: cards[3]),
        ],
      );
    },
  );
}

Widget _staffKpiCard(String label, String value, String detail, IconData icon,
    Color color) {
  return Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.045),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: color.withValues(alpha: 0.18)),
    ),
    child: Row(
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(11),
          ),
          child: Icon(icon, color: color, size: 20),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                value,
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  color: AppPalette.textPrimary,
                  height: 1.05,
                ),
              ),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppPalette.textSecondary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                detail,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 10.5, color: AppPalette.textMuted),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

Widget _buildLiveActivityCards(
    List<QueryDocumentSnapshot> users, List<QueryDocumentSnapshot> plans) {
  final active =
      plans.where((plan) => docStr(plan, 'status') == 'In Progress').toList();

  if (active.isEmpty) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 18),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppPalette.border),
      ),
      child: Row(
        children: [
          const Icon(Icons.person_off_outlined,
              color: AppPalette.textMuted, size: 30),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: const [
                Text(
                  "No experts currently checked in on field visits",
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: AppPalette.textSecondary,
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  "Active visits appear here as soon as a staff member starts a field plan.",
                  style: TextStyle(
                      fontSize: 12, color: AppPalette.textMuted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  return LayoutBuilder(
    builder: (context, constraints) {
      // Keep the fixed card width on desktop, but never overflow a phone.
      final cardWidth = constraints.maxWidth < 300
          ? constraints.maxWidth
          : 300.0;
      return Wrap(
        spacing: 14,
        runSpacing: 14,
        children: active
            .take(8)
            .map((plan) => _buildLiveActivityCard(plan, users,
                width: cardWidth))
            .toList(),
      );
    },
  );
}

Widget _buildLiveActivityCard(
    QueryDocumentSnapshot plan, List<QueryDocumentSnapshot> users,
    {double width = 300}) {
  final data = plan.data() as Map<String, dynamic>? ?? const {};
  final staffDoc = _staffForPlan(users, plan);
  final staffData = staffDoc?.data() as Map<String, dynamic>? ?? const {};
  final name = staffDoc != null
      ? _staffDisplayName(staffData)
      : _staffDisplayName({
          'name': docStr(plan, 'expertName'),
          'email': docStr(plan, 'submittedBy'),
        });
  final department = staffDoc != null
      ? _staffDepartmentOf(staffData)
      : (docStr(plan, 'department').isEmpty
          ? 'General'
          : docStr(plan, 'department'));
  final enterprise = _staffTitleCase(
    _planEnterpriseName(data).isEmpty
        ? docStr(plan, 'enterpriseName')
        : _planEnterpriseName(data),
  );
  final checkIn = _staffCheckInLabel(data);
  final duration = _staffDurationLabel(data);

  return Container(
    width: width,
    padding: const EdgeInsets.all(15),
    decoration: BoxDecoration(
      color: const Color(0xFFF8FAFC),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: const Color(0xFFBBF7D0)),
      boxShadow: [
        BoxShadow(
          color: const Color(0xFF16A34A).withValues(alpha: 0.06),
          blurRadius: 12,
          offset: const Offset(0, 4),
        ),
      ],
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            _staffAvatar(name, radius: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 14.5,
                      color: AppPalette.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: StatusChip(department, color: AppPalette.primary),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            _liveStatusPill(),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            const Icon(Icons.storefront_outlined,
                size: 15, color: AppPalette.textMuted),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                "Enterprise: ${enterprise.isEmpty ? 'Not recorded' : enterprise}",
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppPalette.textSecondary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 5),
        Row(
          children: [
            const Icon(Icons.schedule_rounded,
                size: 14, color: AppPalette.textMuted),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                checkIn.isEmpty
                    ? "Checked in: Not recorded"
                    : "Checked in: $checkIn${duration.isEmpty ? '' : ' · $duration'}",
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 11.5, color: AppPalette.textMuted),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: const BoxDecoration(
                      color: Color(0xFF16A34A),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 5),
                  const Flexible(
                    child: Text(
                      "Active in Gofa",
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF15803D),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            OutlinedButton.icon(
              onPressed: () => setState(() => _currentIndex = 2),
              icon: const Icon(Icons.map_outlined, size: 14),
              label: const Text("Track on Map",
                  style: TextStyle(fontSize: 11.5)),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppPalette.primary,
                side: BorderSide(
                    color: AppPalette.primary.withValues(alpha: 0.4)),
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(9)),
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

Widget _liveStatusPill() {
  const green = Color(0xFF16A34A);
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    decoration: BoxDecoration(
      color: green.withValues(alpha: 0.10),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: green.withValues(alpha: 0.4)),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(
            color: green,
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: green.withValues(alpha: 0.5),
                blurRadius: 5,
                spreadRadius: 1,
              ),
            ],
          ),
        ),
        const SizedBox(width: 5),
        const Text(
          "Live",
          style: TextStyle(
            color: green,
            fontSize: 10,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.4,
          ),
        ),
      ],
    ),
  );
}

Widget _staffAvatar(String name, {double radius = 22}) {
  return CircleAvatar(
    radius: radius,
    backgroundColor: AppPalette.primary.withValues(alpha: 0.12),
    child: Text(
      _staffInitials(name),
      style: TextStyle(
        color: AppPalette.primary,
        fontWeight: FontWeight.w800,
        fontSize: radius * 0.62,
      ),
    ),
  );
}

Widget _staffMetaItem(IconData icon, String text) {
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 13, color: AppPalette.textMuted),
      const SizedBox(width: 4),
      Text(
        text,
        style: const TextStyle(fontSize: 11.5, color: AppPalette.textMuted),
      ),
    ],
  );
}

Widget _buildStaffFilterBar(List<QueryDocumentSnapshot> users) {
  final departments = users
      .map((user) =>
          _staffDepartmentOf(user.data() as Map<String, dynamic>? ?? const {}))
      .toSet()
      .toList()
    ..sort();

  // Dense, evenly padded decoration shared by all three filter fields so the
  // row keeps one compact height instead of overflowing.
  InputDecoration filterDecoration({
    String? label,
    String? hint,
    IconData? icon,
    Widget? suffixIcon,
  }) {
    return appInputDecoration(
      label: label,
      hint: hint,
      icon: icon,
      suffixIcon: suffixIcon,
    ).copyWith(
      isDense: true,
      contentPadding:
          const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    );
  }

  final searchField = TextField(
    controller: _staffSearchController,
    textAlignVertical: TextAlignVertical.center,
    onChanged: (value) => setState(() => _staffSearch = value),
    decoration: filterDecoration(
      label: "Search staff",
      hint: "Search by name, email, or department...",
      icon: Icons.search_rounded,
      suffixIcon: _staffSearch.isEmpty
          ? null
          : IconButton(
              tooltip: "Clear search",
              icon: const Icon(Icons.close_rounded, size: 18),
              onPressed: () {
                _staffSearchController.clear();
                setState(() => _staffSearch = '');
              },
            ),
    ),
  );

  final roleField = DropdownButtonFormField<String>(
    initialValue: _staffRoleFilter,
    isExpanded: true,
    items: const ["All Roles", "Dean", "Dept Head", "Expert"]
        .map((role) => DropdownMenuItem(
              value: role,
              child: Text(role,
                  style: const TextStyle(fontSize: 13),
                  overflow: TextOverflow.ellipsis),
            ))
        .toList(),
    onChanged: (value) =>
        setState(() => _staffRoleFilter = value ?? 'All Roles'),
    decoration: filterDecoration(
      label: "Role",
      icon: Icons.admin_panel_settings_outlined,
    ),
  );

  final selectedDept =
      departments.contains(_staffDeptFilter) ? _staffDeptFilter : null;
  final deptField = DropdownButtonFormField<String>(
    initialValue: selectedDept ?? 'All Departments',
    isExpanded: true,
    items: ["All Departments", ...departments]
        .map((dept) => DropdownMenuItem(
              value: dept,
              child: Text(dept,
                  style: const TextStyle(fontSize: 13),
                  overflow: TextOverflow.ellipsis),
            ))
        .toList(),
    onChanged: (value) =>
        setState(() => _staffDeptFilter = value ?? 'All Departments'),
    decoration: filterDecoration(
      label: "Department",
      icon: Icons.account_tree_outlined,
    ),
  );

  return LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth < 760) {
        // Stack the fields on narrow screens: no nested Row means no chance of
        // a tight vertical constraint or overflow band under the inputs.
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            searchField,
            const SizedBox(height: 10),
            roleField,
            const SizedBox(height: 10),
            deptField,
          ],
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(flex: 3, child: searchField),
          const SizedBox(width: 12),
          Expanded(flex: 2, child: roleField),
          const SizedBox(width: 12),
          Expanded(flex: 2, child: deptField),
        ],
      );
    },
  );
}

List<QueryDocumentSnapshot> _filteredStaff(
    List<QueryDocumentSnapshot> users) {
  final query = _staffSearch.trim().toLowerCase();
  final departments = users
      .map((user) =>
          _staffDepartmentOf(user.data() as Map<String, dynamic>? ?? const {}))
      .toSet();
  final deptFilter =
      departments.contains(_staffDeptFilter) ? _staffDeptFilter : 'All Departments';

  final filtered = users.where((user) {
    final data = user.data() as Map<String, dynamic>? ?? const {};
    if (_staffRoleFilter != 'All Roles' &&
        _staffRoleLabel(data) != _staffRoleFilter) {
      return false;
    }
    if (deptFilter != 'All Departments' &&
        _staffDepartmentOf(data) != deptFilter) {
      return false;
    }
    if (query.isEmpty) return true;
    final haystack = [
      _staffDisplayName(data),
      _staffEmailOf(data),
      _staffDepartmentOf(data),
      _staffRoleLabel(data),
      _staffPhoneOf(data),
    ].join(' ').toLowerCase();
    return haystack.contains(query);
  }).toList();

  filtered.sort((a, b) => _staffDisplayName(
              a.data() as Map<String, dynamic>? ?? const {})
          .toLowerCase()
          .compareTo(_staffDisplayName(
              b.data() as Map<String, dynamic>? ?? const {})
              .toLowerCase()));
  return filtered;
}

Widget _buildStaffDirectory(
    List<QueryDocumentSnapshot> users, List<QueryDocumentSnapshot> plans) {
  if (users.isEmpty) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 44),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppPalette.border),
      ),
      child: Column(
        children: [
          Icon(Icons.group_off_outlined, size: 56, color: Colors.grey.shade400),
          const SizedBox(height: 12),
          Text(
            "No staff members found in this category",
            style: TextStyle(color: Colors.grey.shade600, fontSize: 15),
          ),
        ],
      ),
    );
  }

  final filtered = _filteredStaff(users);
  if (filtered.isEmpty) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppPalette.border),
      ),
      child: Column(
        children: [
          Icon(Icons.search_off_rounded, size: 50, color: Colors.grey.shade400),
          const SizedBox(height: 10),
          Text(
            "No staff match your search or filters",
            style: TextStyle(
                color: Colors.grey.shade700,
                fontSize: 15,
                fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(
            "Try a different name, role, or department.",
            style: TextStyle(color: Colors.grey.shade500, fontSize: 12.5),
          ),
          const SizedBox(height: 10),
          TextButton.icon(
            onPressed: () {
              _staffSearchController.clear();
              setState(() {
                _staffSearch = '';
                _staffRoleFilter = 'All Roles';
                _staffDeptFilter = 'All Departments';
              });
            },
            icon: const Icon(Icons.filter_alt_off_outlined, size: 16),
            label: const Text("Clear filters"),
          ),
        ],
      ),
    );
  }

  // A plain Column keeps every card in the layout flow of the page's
  // SingleChildScrollView, so the directory can never collapse to zero height
  // or be clipped by the enclosing scroll view.
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final user in filtered) _buildStaffCard(user, plans),
      const SizedBox(height: 12),
    ],
  );
}

Widget _buildStaffCard(
    QueryDocumentSnapshot user, List<QueryDocumentSnapshot> plans) {
  final data = user.data() as Map<String, dynamic>? ?? const {};
  final name = _staffDisplayName(data);
  final role = _staffRoleLabel(data);
  final dept = _staffDepartmentOf(data);
  final email = _staffEmailOf(data);
  final phone = _staffPhoneOf(data);
  final lastActive = _staffLastActiveLabel(data);
  final status = _staffStatusLabel(data);
  final incomplete = !_staffHasRealName(data);
  final assigned = _staffAssignedPlans(user, plans);
  final roleColor = role == 'Dean'
      ? const Color(0xFF7C3AED)
      : role == 'Dept Head'
          ? const Color(0xFF0D9488)
          : AppPalette.primary;

  final identity = Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _staffAvatar(name, radius: 23),
      const SizedBox(width: 14),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 16,
                    color: AppPalette.textPrimary,
                  ),
                ),
                if (incomplete)
                  const StatusChip("Profile Incomplete",
                      color: Color(0xFFD97706)),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              email.isEmpty ? "No email on record" : email,
              style: const TextStyle(
                  fontSize: 12.5, color: AppPalette.textMuted),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                StatusChip(role, color: roleColor),
                StatusChip(dept, color: AppPalette.primary),
                if (status.isNotEmpty)
                  StatusChip(status, color: const Color(0xFF16A34A)),
              ],
            ),
            if (phone.isNotEmpty || lastActive.isNotEmpty) ...[
              const SizedBox(height: 7),
              Wrap(
                spacing: 14,
                runSpacing: 4,
                children: [
                  if (phone.isNotEmpty)
                    _staffMetaItem(Icons.phone_outlined, phone),
                  if (lastActive.isNotEmpty)
                    _staffMetaItem(
                        Icons.schedule_rounded, "Last active: $lastActive"),
                ],
              ),
            ],
          ],
        ),
      ),
    ],
  );

  final actions = Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      _StaffTasksButton(
        count: assigned.length,
        onTap: () => _showStaffDetails(user, plans),
      ),
      const SizedBox(width: 4),
      IconButton(
        tooltip: "Edit staff member",
        icon: Icon(Icons.edit_outlined,
            size: 19, color: Colors.blue.shade600),
        onPressed: () => _editStaff(user),
      ),
      IconButton(
        tooltip: "Delete staff member",
        icon: const Icon(Icons.delete_outline,
            size: 19, color: Colors.redAccent),
        onPressed: () => _deleteStaff(user.id, name),
      ),
    ],
  );

  return Container(
    margin: const EdgeInsets.only(bottom: 12),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: AppPalette.border),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.03),
          blurRadius: 10,
          offset: const Offset(0, 3),
        ),
      ],
    ),
    child: LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 650;
        return Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 12, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (narrow) ...[
                identity,
                const SizedBox(height: 8),
                Align(alignment: Alignment.centerRight, child: actions),
              ] else
                Row(
                  children: [
                    Expanded(child: identity),
                    const SizedBox(width: 10),
                    actions,
                  ],
                ),
            ],
          ),
        );
      },
    ),
  );
}

void _showStaffDetails(
    QueryDocumentSnapshot user, List<QueryDocumentSnapshot> plans) {
  final data = user.data() as Map<String, dynamic>? ?? const {};
  final name = _staffDisplayName(data);
  final role = _staffRoleLabel(data);
  final dept = _staffDepartmentOf(data);
  final email = _staffEmailOf(data);
  final phone = _staffPhoneOf(data);
  final lastActive = _staffLastActiveLabel(data);
  final status = _staffStatusLabel(data);
  final incomplete = !_staffHasRealName(data);
  final assigned = _staffAssignedPlans(user, plans);
  final enterprises = <String>{};
  for (final plan in assigned) {
    final enterprise = _staffTitleCase(
        _planEnterpriseName(plan.data() as Map<String, dynamic>? ?? const {}));
    if (enterprise.isNotEmpty) enterprises.add(enterprise);
  }
  final completed = assigned
      .where((plan) => docStr(plan, 'status') == 'Completed')
      .length;

  showDialog(
    context: context,
    builder: (dialogContext) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      titlePadding: const EdgeInsets.fromLTRB(22, 20, 16, 0),
      title: Row(
        children: [
          _staffAvatar(name, radius: 24),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: const TextStyle(
                      fontSize: 17, fontWeight: FontWeight.w800),
                ),
                Text(
                  email.isEmpty ? "No email on record" : email,
                  style: const TextStyle(
                      fontSize: 12, color: AppPalette.textMuted),
                ),
              ],
            ),
          ),
          if (incomplete)
            const StatusChip("Profile Incomplete", color: Color(0xFFD97706)),
        ],
      ),
      content: SizedBox(
        width: AppPalette.dialogWidth(context, max: 660),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  StatusChip(role,
                      color: role == 'Dean'
                          ? const Color(0xFF7C3AED)
                          : role == 'Dept Head'
                              ? const Color(0xFF0D9488)
                              : AppPalette.primary),
                  StatusChip(dept, color: AppPalette.primary),
                  if (status.isNotEmpty)
                    StatusChip(status, color: const Color(0xFF16A34A)),
                ],
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppPalette.border),
                ),
                child: Row(
                  children: [
                    Expanded(
                        child: _staffDetailStat("Assigned Tasks",
                            "${assigned.length}", Icons.assignment_outlined)),
                    Expanded(
                        child: _staffDetailStat("Enterprises",
                            "${enterprises.length}", Icons.storefront_outlined)),
                    Expanded(
                        child: _staffDetailStat(
                            "Completed", "$completed", Icons.description_outlined)),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              _staffModalHeading("Contact & Account"),
              _reportDetailRow("Email",
                  email.isEmpty ? "Not recorded" : email),
              _reportDetailRow("Phone",
                  phone.isEmpty ? "Not recorded" : phone),
              _reportDetailRow("Role", role),
              _reportDetailRow("Department", dept),
              _reportDetailRow("Last active",
                  lastActive.isEmpty ? "Not recorded" : lastActive),
              const SizedBox(height: 16),
              _staffModalHeading("Assigned Enterprises"),
              const SizedBox(height: 6),
              if (enterprises.isEmpty)
                const Text(
                  "No enterprises assigned yet.",
                  style: TextStyle(
                      fontSize: 12.5, color: AppPalette.textMuted),
                )
              else
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: enterprises
                      .map((enterprise) => StatusChip(enterprise,
                          color: AppPalette.primary))
                      .toList(),
                ),
              const SizedBox(height: 16),
              _staffModalHeading("Assigned Tasks & Visits"),
              const SizedBox(height: 8),
              if (assigned.isEmpty)
                const Text(
                  "No tasks assigned yet. Use “Assign Task” to schedule a field visit.",
                  style: TextStyle(
                      fontSize: 12.5, color: AppPalette.textMuted),
                )
              else
                ...assigned.take(8).map(_staffTaskTile),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text("Close",
              style: TextStyle(color: AppPalette.textMuted)),
        ),
        GradientButton(
          label: "Assign Task",
          icon: Icons.add_task_rounded,
          width: 160,
          height: 44,
          fontSize: 13,
          onPressed: () {
            Navigator.pop(dialogContext);
            _showAssignTaskDialog(user);
          },
        ),
      ],
    ),
  );
}

Widget _staffDetailStat(String label, String value, IconData icon) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          Icon(icon, size: 14, color: AppPalette.primary),
          const SizedBox(width: 5),
          Text(
            value,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: AppPalette.textPrimary,
            ),
          ),
        ],
      ),
      const SizedBox(height: 2),
      Text(
        label,
        style: const TextStyle(fontSize: 11, color: AppPalette.textMuted),
      ),
    ],
  );
}

Widget _staffModalHeading(String text) {
  return Text(
    text,
    style: const TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w800,
      letterSpacing: 0.4,
      color: AppPalette.textSecondary,
    ),
  );
}

Widget _staffTaskTile(QueryDocumentSnapshot plan) {
  final data = plan.data() as Map<String, dynamic>? ?? const {};
  final status = docStr(plan, 'status').isEmpty ? 'Pending' : docStr(plan, 'status');
  final enterprise = _staffTitleCase(_planEnterpriseName(data));
  final task = (data['tasks'] ?? data['description'] ?? '').toString().trim();
  final window = _reportVisitPeriod(data);

  return Container(
    margin: const EdgeInsets.only(bottom: 8),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: const Color(0xFFF8FAFC),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: AppPalette.border),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                enterprise.isEmpty ? "Unnamed enterprise" : enterprise,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13.5,
                  color: AppPalette.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: 8),
            _statusChip(status, AppPalette.statusColor(status)),
          ],
        ),
        if (task.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            task,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
                fontSize: 12, color: AppPalette.textSecondary),
          ),
        ],
        const SizedBox(height: 5),
        Row(
          children: [
            const Icon(Icons.event_outlined,
                size: 12, color: AppPalette.textMuted),
            const SizedBox(width: 4),
            Text(
              window,
              style: const TextStyle(
                  fontSize: 11, color: AppPalette.textMuted),
            ),
          ],
        ),
      ],
    ),
  );
}

Widget _staffDateField(String label, DateTime? value, VoidCallback onTap) {
  return InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(12),
    child: InputDecorator(
      decoration: appInputDecoration(
          label: label, icon: Icons.event_outlined),
      child: Text(
        value == null ? "Select date" : DateFormat('dd MMM yyyy').format(value),
        style: TextStyle(
          fontSize: 13,
          color:
              value == null ? AppPalette.textMuted : AppPalette.textPrimary,
        ),
      ),
    ),
  );
}

Future<void> _showAssignTaskDialog(QueryDocumentSnapshot user) async {
  final staff = user.data() as Map<String, dynamic>? ?? const {};
  final staffName = _staffDisplayName(staff);
  final staffEmail = _staffEmailOf(staff);
  final staffDept = _staffDepartmentOf(staff);
  final taskController = TextEditingController();
  DateTime? startDate;
  DateTime? endDate;
  String? enterpriseId;
  Map<String, dynamic>? selectedEnterprise;
  bool saving = false;
  bool loadingEnterprises = true;
  List<QueryDocumentSnapshot> enterprises = <QueryDocumentSnapshot>[];

  try {
    final snapshot =
        await FirebaseFirestore.instance.collection('enterprises').get();
    enterprises = snapshot.docs.toList()
      ..sort((a, b) => docStr(a, 'entName')
          .toLowerCase()
          .compareTo(docStr(b, 'entName').toLowerCase()));
  } catch (_) {
    // Leave the list empty; the dialog explains that enterprises are needed.
  }
  loadingEnterprises = false;
  if (!mounted) {
    taskController.dispose();
    return;
  }

  await showDialog(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) {
        Future<void> pickDate({required bool isStart}) async {
          final picked = await showDatePicker(
            context: dialogContext,
            initialDate: (isStart ? startDate : endDate) ?? DateTime.now(),
            firstDate: DateTime(DateTime.now().year - 1),
            lastDate: DateTime(DateTime.now().year + 3),
          );
          if (picked == null) return;
          setDialogState(() {
            if (isStart) {
              startDate = picked;
            } else {
              endDate = picked;
            }
          });
        }

        return AlertDialog(
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20)),
          titlePadding: const EdgeInsets.fromLTRB(22, 20, 16, 0),
          title: Row(
            children: [
              _staffAvatar(staffName, radius: 22),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      "Assign Field Task",
                      style: TextStyle(
                          fontSize: 17, fontWeight: FontWeight.w800),
                    ),
                    Text(
                      staffName,
                      style: const TextStyle(
                          fontSize: 12.5, color: AppPalette.textMuted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: AppPalette.dialogWidth(context, max: 520),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (loadingEnterprises)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 20),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (enterprises.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFEF3C7),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Text(
                        "No enterprises are available to assign. Add an enterprise to the registry first.",
                        style: TextStyle(fontSize: 12.5),
                      ),
                    )
                  else
                    DropdownButtonFormField<String>(
                      initialValue: enterpriseId,
                      isExpanded: true,
                      items: enterprises
                          .map((enterprise) => DropdownMenuItem(
                                value: enterprise.id,
                                child: Text(
                                  docStr(enterprise, 'entName').isEmpty
                                      ? "Unnamed enterprise"
                                      : docStr(enterprise, 'entName'),
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 13),
                                ),
                              ))
                          .toList(),
                      onChanged: (value) => setDialogState(() {
                        enterpriseId = value;
                        selectedEnterprise = null;
                        for (final enterprise in enterprises) {
                          if (enterprise.id == value) {
                            selectedEnterprise =
                                enterprise.data() as Map<String, dynamic>?;
                            break;
                          }
                        }
                      }),
                      decoration: appInputDecoration(
                        label: "Enterprise",
                        icon: Icons.storefront_outlined,
                      ),
                    ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: taskController,
                    maxLines: 3,
                    decoration: appInputDecoration(
                      label: "Task / objective",
                      hint: "e.g. Train staff on inventory records",
                      icon: Icons.task_alt_rounded,
                      alignLabel: true,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: _staffDateField(
                          "Start date",
                          startDate,
                          () => pickDate(isStart: true),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _staffDateField(
                          "End date",
                          endDate,
                          () => pickDate(isStart: false),
                        ),
                      ),
                    ],
                  ),
                  if (startDate != null &&
                      endDate != null &&
                      endDate!.isBefore(startDate!)) ...[
                    const SizedBox(height: 8),
                    const Text(
                      "End date cannot be before the start date.",
                      style: TextStyle(
                          color: Color(0xFFDC2626), fontSize: 12),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed:
                  saving ? null : () => Navigator.pop(dialogContext),
              child: const Text("Cancel",
                  style: TextStyle(color: AppPalette.textMuted)),
            ),
            GradientButton(
              label: saving ? "Assigning…" : "Assign Task",
              icon: Icons.add_task_rounded,
              width: 170,
              height: 44,
              fontSize: 13,
              onPressed: saving
                  ? null
                  : () async {
                      final task = taskController.text.trim();
                      if (enterpriseId == null || selectedEnterprise == null) {
                        ScaffoldMessenger.of(dialogContext).showSnackBar(
                          const SnackBar(
                              content: Text(
                                  "Please choose the enterprise for this task.")),
                        );
                        return;
                      }
                      if (task.isEmpty) {
                        ScaffoldMessenger.of(dialogContext).showSnackBar(
                          const SnackBar(
                              content: Text(
                                  "Describe the task the staff member should complete.")),
                        );
                        return;
                      }
                      if (startDate == null || endDate == null) {
                        ScaffoldMessenger.of(dialogContext).showSnackBar(
                          const SnackBar(
                              content: Text(
                                  "Please choose the visit start and end dates.")),
                        );
                        return;
                      }
                      if (endDate!.isBefore(startDate!)) {
                        ScaffoldMessenger.of(dialogContext).showSnackBar(
                          const SnackBar(
                              content: Text(
                                  "End date cannot be before the start date.")),
                        );
                        return;
                      }
                      setDialogState(() => saving = true);
                      final enterprise = selectedEnterprise ?? const {};
                      final enterpriseName =
                          (enterprise['entName'] ?? '').toString().trim();
                      final enterpriseDept =
                          (enterprise['department'] ?? '').toString().trim();
                      try {
                        final deanEmail =
                            FirebaseAuth.instance.currentUser?.email ??
                                'Dean';
                        await FirebaseFirestore.instance
                            .collection('expert_plans')
                            .add({
                          'targetEnterprise':
                              _staffTitleCase(enterpriseName),
                          'enterpriseName': enterpriseName,
                          'enterpriseId': enterpriseId,
                          'location':
                              (enterprise['woreda'] ?? '').toString().trim(),
                          'description': task,
                          'tasks': task,
                          'department': enterpriseDept.isEmpty
                              ? staffDept
                              : enterpriseDept,
                          'expertName': staffName,
                          'expertEmail': staffEmail,
                          'submittedBy':
                              staffEmail.isEmpty ? deanEmail : staffEmail,
                          'expertId': user.id,
                          'startDate':
                              DateFormat('yyyy-MM-dd').format(startDate!),
                          'endDate':
                              DateFormat('yyyy-MM-dd').format(endDate!),
                          'status': 'Approved',
                          'assignedBy': deanEmail,
                          'assignmentSource': 'Dean — Staff Management',
                          'timestamp': FieldValue.serverTimestamp(),
                        });
                        if (dialogContext.mounted) {
                          Navigator.pop(dialogContext);
                        }
                        if (!mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                              content:
                                  Text("Task assigned to $staffName.")),
                        );
                      } catch (error) {
                        if (!dialogContext.mounted) return;
                        setDialogState(() => saving = false);
                        ScaffoldMessenger.of(dialogContext).showSnackBar(
                          SnackBar(
                              content:
                                  Text("Could not assign task: $error")),
                        );
                      }
                    },
            ),
          ],
        );
      },
    ),
  );
  taskController.dispose();
}


// Create a brand-new login account for a staff member (Expert, Dept Head or Dean)
void _showAddStaffDialog(BuildContext context) {
  final nameController = TextEditingController();
  final emailController = TextEditingController();
  final passwordController = TextEditingController();
  String role = 'expert';
  String department = 'ICT';
  bool saving = false;

  showDialog(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: Column(
          children: [
            IconBubble(icon: Icons.person_add_alt_1_rounded, color: AppPalette.primary, size: 52),
            const SizedBox(height: 12),
            const Text("Add New Staff / User", textAlign: TextAlign.center),
          ],
        ),
        content: SizedBox(
          width: AppPalette.dialogWidth(context, max: 440),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: nameController,
                  decoration: appInputDecoration(label: "Full Name", icon: Icons.person_outline),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: emailController,
                  decoration: appInputDecoration(label: "Email Address", icon: Icons.email_outlined),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: passwordController,
                  obscureText: true,
                  decoration: appInputDecoration(label: "Initial Password", icon: Icons.lock_outline),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: role,
                  items: const [
                    DropdownMenuItem(value: 'expert', child: Text("Expert")),
                    DropdownMenuItem(value: 'deptHead', child: Text("Department Head")),
                    DropdownMenuItem(value: 'dean', child: Text("Dean")),
                  ],
                  onChanged: (v) => setDialogState(() => role = v ?? 'expert'),
                  decoration: appInputDecoration(label: "Role", icon: Icons.admin_panel_settings_outlined),
                ),
                if (role != 'dean') ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: department,
                    items: _collegeDepartments
                        .map((d) => DropdownMenuItem(value: d, child: Text(d)))
                        .toList(),
                    onChanged: (v) => setDialogState(() => department = v ?? 'ICT'),
                    decoration: appInputDecoration(label: "Department", icon: Icons.account_tree_outlined),
                  ),
                ],
                if (role == 'dean') ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppPalette.primary.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppPalette.primary.withValues(alpha: 0.2)),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.school_outlined, size: 18, color: AppPalette.primary),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            "Dean accounts are college-wide (College Administration) and won't appear in a department list.",
                            style: TextStyle(fontSize: 12.5, color: AppPalette.textSecondary),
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
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text("Cancel", style: TextStyle(color: AppPalette.textMuted)),
          ),
          GradientButton(
            label: saving ? "Creating…" : "Create User",
            icon: Icons.person_add_alt_1_rounded,
            width: 170,
            height: 46,
            fontSize: 13,
            onPressed: saving
                ? null
                : () async {
                    if (nameController.text.trim().isEmpty ||
                        emailController.text.trim().isEmpty ||
                        passwordController.text.isEmpty) {
                      ScaffoldMessenger.of(dialogContext).showSnackBar(
                        const SnackBar(content: Text("Please fill in all fields")),
                      );
                      return;
                    }
                    final emailError = emailField(emailController.text);
                    if (emailError != null) {
                      ScaffoldMessenger.of(dialogContext).showSnackBar(
                        SnackBar(content: Text(emailError)),
                      );
                      return;
                    }
                    if (passwordController.text.length < 6) {
                      ScaffoldMessenger.of(dialogContext).showSnackBar(
                        const SnackBar(
                            content: Text("Password must be at least 6 characters")),
                      );
                      return;
                    }
                    setDialogState(() => saving = true);
                    UserCredential? cred;
                    try {
                      // 1. Create the Firebase Auth login account so the user can sign in.
                      cred = await FirebaseAuth.instance
                          .createUserWithEmailAndPassword(
                        email: emailController.text.trim(),
                        password: passwordController.text.trim(),
                      );
                      // 2. Create the profile — Deans are college-wide, everyone
                      //    else belongs to their chosen department.
                      await FirebaseFirestore.instance
                          .collection('users')
                          .doc(cred.user!.uid)
                          .set({
                        'uid': cred.user!.uid,
                        'fullName': nameController.text.trim(),
                        'name': nameController.text.trim(), // legacy display alias
                        'email': emailController.text.trim(),
                        'role': role,
                        'department': role == 'dean' ? 'College Administration' : department,
                        'createdBy': FirebaseAuth.instance.currentUser?.uid,
                        'createdAt': FieldValue.serverTimestamp(),
                      });
                      if (dialogContext.mounted) Navigator.pop(dialogContext);
                      if (!mounted) return;
                      if (!context.mounted) return;
                      final roleLabel =
                          role == 'dean'
                              ? 'Dean'
                              : (role == 'deptHead' ? 'Department Head' : 'Expert');
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                            content: Text(
                                "$roleLabel account created — they can sign in now.")),
                      );
                    } on FirebaseAuthException catch (e) {
                      if (!dialogContext.mounted) return;
                      setDialogState(() => saving = false);
                      ScaffoldMessenger.of(dialogContext).showSnackBar(
                        SnackBar(content: Text(e.message ?? "Could not create user")),
                      );
                    } catch (e) {
                      // Roll back the auth account if the profile write failed,
                      // so the new user can't get stuck without a users doc.
                      if (cred != null) {
                        try {
                          await cred.user?.delete();
                        } catch (_) {}
                      }
                      if (!dialogContext.mounted) return;
                      setDialogState(() => saving = false);
                      ScaffoldMessenger.of(dialogContext).showSnackBar(
                        SnackBar(content: Text("Error: $e")),
                      );
                    }
                  },
          ),
        ],
      ),
    ),
  );
}
// ==================== BROADCAST TOOL (COLLEGE-WIDE / DEPT / ROLE) ====================
void _showBroadcastDialog() {
  final subjectController = TextEditingController();
  final messageController = TextEditingController();
  String audience = 'all'; // 'all' | 'department' | 'role'
  String department = 'ICT';
  String roleTarget = 'expert';
  String priority = 'Normal';
  bool sending = false;

  showDialog(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: Column(
          children: [
            IconBubble(icon: Icons.campaign_rounded, color: AppPalette.primary, size: 52),
            const SizedBox(height: 12),
            const Text("Broadcast Message", textAlign: TextAlign.center),
          ],
        ),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: subjectController,
                  decoration: appInputDecoration(label: "Subject / Title", icon: Icons.title),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: messageController,
                  maxLines: 4,
                  decoration: appInputDecoration(
                    label: "Message Body",
                    icon: Icons.message_outlined,
                    alignLabel: true,
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: audience,
                  items: const [
                    DropdownMenuItem(value: 'all', child: Text("College-Wide (All Staff)")),
                    DropdownMenuItem(value: 'department', child: Text("Specific Department")),
                    DropdownMenuItem(value: 'role', child: Text("Specific Role")),
                  ],
                  onChanged: (v) => setDialogState(() => audience = v ?? 'all'),
                  decoration: appInputDecoration(
                      label: "Target Audience", icon: Icons.people_alt_outlined),
                ),
                if (audience == 'department') ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: department,
                    items: _collegeDepartments
                        .map((d) => DropdownMenuItem(value: d, child: Text(d)))
                        .toList(),
                    onChanged: (v) => setDialogState(() => department = v ?? 'ICT'),
                    decoration: appInputDecoration(label: "Department", icon: Icons.account_tree_outlined),
                  ),
                ],
                if (audience == 'role') ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: roleTarget,
                    items: const [
                      DropdownMenuItem(value: 'expert', child: Text("All Experts")),
                      DropdownMenuItem(value: 'deptHead', child: Text("All Department Heads")),
                      DropdownMenuItem(value: 'dean', child: Text("All Deans")),
                    ],
                    onChanged: (v) => setDialogState(() => roleTarget = v ?? 'expert'),
                    decoration: appInputDecoration(label: "Role", icon: Icons.badge_outlined),
                  ),
                ],
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: priority,
                  items: ['High', 'Normal', 'Low']
                      .map((p) => DropdownMenuItem(value: p, child: Text(p)))
                      .toList(),
                  onChanged: (v) => setDialogState(() => priority = v ?? 'Normal'),
                  decoration: appInputDecoration(label: "Priority", icon: Icons.priority_high_rounded),
                ),
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppPalette.primary.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppPalette.primary.withValues(alpha: 0.2)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.notifications_active_outlined, size: 18, color: AppPalette.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _broadcastAudienceLabel(audience, department, roleTarget),
                          style: TextStyle(fontSize: 12.5, color: AppPalette.textSecondary),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text("Cancel", style: TextStyle(color: AppPalette.textMuted)),
          ),
          GradientButton(
            label: sending ? "Sending…" : "Send Broadcast",
            icon: Icons.send_rounded,
            width: 180,
            height: 46,
            fontSize: 13,
            onPressed: sending
                ? null
                : () async {
                    if (subjectController.text.trim().isEmpty ||
                        messageController.text.trim().isEmpty) {
                      ScaffoldMessenger.of(dialogContext).showSnackBar(
                        const SnackBar(
                            content: Text("Please fill in subject and message")),
                      );
                      return;
                    }
                    setDialogState(() => sending = true);
                    final ok = await _sendBroadcast(
                      title: subjectController.text.trim(),
                      message: messageController.text.trim(),
                      audience: audience,
                      department: department,
                      roleTarget: roleTarget,
                      priority: priority,
                    );
                    if (!dialogContext.mounted) return;
                    if (ok) {
                      Navigator.pop(dialogContext);
                    } else {
                      setDialogState(() => sending = false);
                    }
                  },
          ),
        ],
      ),
    ),
  );
}

// Human-readable summary of who will receive the broadcast.
String _broadcastAudienceLabel(String audience, String department, String roleTarget) {
  switch (audience) {
    case 'department':
      return "Will be delivered to every staff member in $department.";
    case 'role':
      final label = roleTarget == 'expert'
          ? 'All Experts'
          : (roleTarget == 'deptHead' ? 'All Department Heads' : 'All Deans');
      return "Will be delivered to $label.";
    default:
      return "Will be delivered to all staff college-wide.";
  }
}

// Publish the broadcast to the 'notifications' collection — every dashboard's
// NotificationBell reads this collection and filters by audience/department/roles.
Future<bool> _sendBroadcast({
  required String title,
  required String message,
  required String audience,
  required String department,
  required String roleTarget,
  required String priority,
}) async {
  try {
    switch (audience) {
      case 'department':
        await pushNotification(
          title: title,
          message: message,
          audience: 'department',
          department: department,
          priority: priority,
          type: 'announcement',
        );
      case 'role':
        await pushNotification(
          title: title,
          message: message,
          audience: 'all',
          roles: [roleTarget],
          priority: priority,
          type: 'announcement',
        );
      default:
        await pushNotification(
          title: title,
          message: message,
          audience: 'all',
          priority: priority,
          type: 'announcement',
        );
    }
    if (!mounted) return true;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
          content: Text(
              "Broadcast sent — staff will see it in their notification bell.")),
    );
    return true;
  } catch (e) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text("Broadcast failed: $e")),
      );
    }
    return false;
  }
}

Widget _buildScheduleOverviewView() {
  final bool narrow = MediaQuery.sizeOf(context).width < 700;
  return Container(
    margin: EdgeInsets.all(narrow ? 12 : 30),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.calendar_month_rounded, color: Color(0xFF0D47A1), size: 30),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text("College Schedule Overview",
                      style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: Color(0xFF1E293B))),
                  Text("Read-only view of all weekly visit schedules across departments",
                      style: TextStyle(color: Colors.blueGrey.shade400, fontSize: 13)),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        Expanded(
          child: StreamBuilder<QuerySnapshot>(
            stream: FirebaseFirestore.instance
                .collection('expert_schedules')
                .orderBy('createdAt', descending: true)
                .snapshots(),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return Center(child: Text("Error loading schedules: ${snapshot.error}"));
              }
              final all = snapshot.data?.docs ?? [];

              // Build filter options from the loaded schedules.
              final departments = <String>{};
              final experts = <String>{};
              for (final d in all) {
                final m = d.data() as Map<String, dynamic>;
                final dept = (m['department'] ?? '').toString();
                if (dept.isNotEmpty) departments.add(dept);
                final name = (m['expertName'] ?? '').toString();
                if (name.isNotEmpty) experts.add(name);
              }
              final deptList = <String>['All', ...departments]..sort();
              final expertList = <String>['All', ...experts]..sort();
              final deptFilter = deptList.contains(_scheduleDeptFilter)
                  ? _scheduleDeptFilter
                  : 'All';
              final expertFilter = expertList.contains(_scheduleExpertFilter)
                  ? _scheduleExpertFilter
                  : 'All';

              final filtered = all.where((d) {
                final m = d.data() as Map<String, dynamic>;
                final dept = (m['department'] ?? '').toString();
                final name = (m['expertName'] ?? '').toString();
                if (deptFilter != 'All' && dept != deptFilter) return false;
                if (expertFilter != 'All' && name != expertFilter) return false;
                return true;
              }).toList();

              return Column(
                children: [
                  Row(
                    children: [
                      SizedBox(
                        width: 230,
                        child: DropdownButtonFormField<String>(
                          initialValue: deptFilter,
                          items: deptList
                              .map((d) => DropdownMenuItem(value: d, child: Text(d)))
                              .toList(),
                          onChanged: (v) =>
                              setState(() => _scheduleDeptFilter = v ?? 'All'),
                          decoration: appInputDecoration(
                              label: "Department", icon: Icons.account_tree_outlined),
                        ),
                      ),
                      const SizedBox(width: 14),
                      SizedBox(
                        width: 230,
                        child: DropdownButtonFormField<String>(
                          initialValue: expertFilter,
                          items: expertList
                              .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                              .toList(),
                          onChanged: (v) =>
                              setState(() => _scheduleExpertFilter = v ?? 'All'),
                          decoration: appInputDecoration(
                              label: "Expert", icon: Icons.person_outline),
                        ),
                      ),
                      const Spacer(),
                      Text(
                        "${filtered.length} schedule${filtered.length == 1 ? '' : 's'}",
                        style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.blueGrey),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Expanded(
                    child: filtered.isEmpty
                        ? Center(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.event_busy_outlined, size: 60, color: Colors.grey.shade400),
                                const SizedBox(height: 10),
                                Text("No schedules match the selected filters.",
                                    style: TextStyle(color: Colors.grey.shade600, fontSize: 15)),
                              ],
                            ),
                          )
                        : SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: DataTable(
                              columns: const [
                                DataColumn(label: Text("Expert")),
                                DataColumn(label: Text("Department")),
                                DataColumn(label: Text("Enterprise")),
                                DataColumn(label: Text("Days")),
                                DataColumn(label: Text("Week")),
                                DataColumn(label: Text("Objectives")),
                              ],
                              rows: filtered.map((d) {
                                final m = d.data() as Map<String, dynamic>;
                                final days = m['days'];
                                final dayList = days is List ? days.join(', ') : '—';
                                return DataRow(cells: [
                                  DataCell(Text((m['expertName'] ?? '—').toString())),
                                  DataCell(Text((m['department'] ?? '—').toString())),
                                  DataCell(Text((m['enterpriseName'] ?? '—').toString())),
                                  DataCell(Text(dayList)),
                                  DataCell(Text(
                                      "${_fmtSchedDate(m['startDate'])} → ${_fmtSchedDate(m['endDate'])}")),
                                  DataCell(SizedBox(
                                    width: 260,
                                    child: Text(
                                      (m['objectives'] ?? '').toString(),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  )),
                                ]);
                              }).toList(),
                            ),
                          ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    ),
  );
}

String _fmtSchedDate(Object? raw) {
  if (raw == null) return '—';
  final s = raw.toString();
  if (s.isEmpty) return '—';
  try {
    return DateFormat('dd MMM yyyy').format(DateTime.parse(s));
  } catch (_) {
    return s;
  }
}

Widget _buildSettingsView() {
  final bool narrow = MediaQuery.sizeOf(context).width < 700;
  return SingleChildScrollView(
    padding: EdgeInsets.all(narrow ? 12 : 30),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text("System Configuration", 
          style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: Color(0xFF1E293B))),
        const Text("Manage college-wide parameters and data standards", 
          style: TextStyle(color: Colors.grey)),
        const SizedBox(height: 30),

        // Settings Grid
        GridView.count(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          crossAxisCount: narrow ? 1 : 2, // Stack cards on phones
          childAspectRatio: narrow ? 3.0 : 2.5,
          crossAxisSpacing: 20,
          mainAxisSpacing: 20,
          children: [
            _settingsTile(
              title: "Profile Edit",
              subtitle: "Photo, name & contact details",
              icon: Icons.manage_accounts_rounded,
              color: Colors.indigo,
              onTap: () async {
                final updated = await showProfileEditDialog(context);
                if (!mounted || updated == null) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text("Profile updated successfully."),
                    behavior: SnackBarBehavior.floating,
                  ),
                );
              },
            ),
            _settingsTile(
              title: "Regional Data",
              subtitle: "Edit Woredas & Kebeles",
              icon: Icons.map_rounded,
              color: Colors.blue,
              onTap: () => _showComingSoon("Regional Data"),
            ),
            _settingsTile(
              title: "Sector Categories",
              subtitle: "ከ/ግብርና፣ ኮብል ንጣፍ፣ እንጨት እና ሌሎች ዘርፎች",
              icon: Icons.category_rounded,
              color: Colors.orange,
              onTap: _showSectorRegistry,
            ),
            _settingsTile(
              title: "Backup & Export",
              subtitle: "Download CSV/JSON Reports",
              icon: Icons.cloud_download_rounded,
              color: Colors.green,
              onTap: _showBackupExportDialog,
            ),
            _settingsTile(
              title: "Change Password",
              subtitle: "Update your sign-in credentials",
              icon: Icons.password_rounded,
              color: Colors.purple,
              onTap: () async {
                final changed = await showChangePasswordDialog(context);
                if (!changed) return;
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                        content: Text("Password updated successfully.")),
                  );
              },
            ),
          ],
        ),
      ],
    ),
  );
}

Widget _settingsTile({required String title, required String subtitle, required IconData icon, required Color color, required VoidCallback onTap}) {
  return InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(15),
    child: Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: Colors.grey.shade200),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.02), blurRadius: 10)],
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(12)),
            child: Icon(icon, color: color, size: 28),
          ),
          const SizedBox(width: 15),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                Text(subtitle, style: TextStyle(color: Colors.grey.shade500, fontSize: 12)),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

// Helper for unfinished features
void _showComingSoon(String feature) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text("$feature module is being finalized for GIC.")),
  );
}

// ---------------------------------------------------------------------------
// Settings: Sector & support registry
// ---------------------------------------------------------------------------
Future<void> _showSectorRegistry() async {
  await showDialog<void>(
    context: context,
    builder: (_) => const _SectorSupportRegistryDialog(),
  );
}

// ---------------------------------------------------------------------------
// Settings: Backup & Export
// ---------------------------------------------------------------------------
Future<void> _showBackupExportDialog() async {
  final choice = await showDialog<String>(
    context: context,
    builder: (_) => const _BackupExportDialog(),
  );
  if (!mounted || choice == null) return;
  await _runBackupExport(choice);
}

Future<void> _runBackupExport(String choice) async {
  final messenger = ScaffoldMessenger.of(context);
  messenger.showSnackBar(const SnackBar(
    content: Text('Preparing export…'),
    duration: Duration(seconds: 2),
    behavior: SnackBarBehavior.floating,
  ));

  try {
    final firestore = FirebaseFirestore.instance;
    switch (choice) {
      case 'enterprises':
        final snap = await firestore.collection('enterprises').get();
        final wrote = await _saveCsvExport('GIC_Enterprises', snap.docs);
        _exportNotice(messenger, wrote, 'Enterprise registry');
        break;
      case 'staff':
        final snap = await firestore.collection('users').get();
        final wrote = await _saveCsvExport('GIC_Staff_Directory', snap.docs);
        _exportNotice(messenger, wrote, 'Staff directory');
        break;
      case 'reports':
        final snap = await firestore
            .collection('expert_plans')
            .where('status', isEqualTo: 'Completed')
            .get();
        final wrote = await _saveCsvExport('GIC_Support_Reports', snap.docs);
        _exportNotice(messenger, wrote, 'Support reports');
        break;
      case 'backup':
        final results = await Future.wait<QuerySnapshot>([
          firestore.collection('enterprises').get(),
          firestore.collection('users').get(),
          firestore.collection('expert_plans').get(),
        ]);
        final hasData = results.any((snap) => snap.docs.isNotEmpty);
        if (hasData) {
          Map<String, dynamic> collectionPayload(QuerySnapshot snap) => {
                for (final doc in snap.docs)
                  doc.id: _jsonSafe(doc.data()),
              };
          final payload = <String, dynamic>{
            'exportedAt': DateTime.now().toIso8601String(),
            'enterprises': collectionPayload(results[0]),
            'users': collectionPayload(results[1]),
            'expert_plans': collectionPayload(results[2]),
          };
          await FileSaver.instance.saveFile(
            name: 'GIC_Backup_${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}',
            bytes: Uint8List.fromList(utf8.encode(
                const JsonEncoder.withIndent('  ').convert(payload))),
            ext: 'json',
            mimeType: MimeType.json,
          );
        }
        _exportNotice(messenger, hasData, 'Full backup');
        break;
    }
  } catch (e) {
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: Text('Export failed: $e'),
      behavior: SnackBarBehavior.floating,
      backgroundColor: const Color(0xFFDC2626),
    ));
  }
}

/// Writes [docs] to a CSV download. Returns false when there was nothing to
/// export (so the caller can show a clear empty notice).
Future<bool> _saveCsvExport(
    String fileName, List<DocumentSnapshot> docs) async {
  if (docs.isEmpty) return false;

  final keys = <String>{};
  for (final doc in docs) {
    final data = doc.data() as Map<String, dynamic>? ?? const {};
    keys.addAll(data.keys);
  }
  final columns = keys.toList()..sort();

  final buffer = StringBuffer();
  buffer.writeln(
      ['Document ID', ...columns].map(_csvField).join(','));
  for (final doc in docs) {
    final data = doc.data() as Map<String, dynamic>? ?? const {};
    buffer.writeln([
      doc.id,
      for (final column in columns) _csvValue(data[column]),
    ].map(_csvField).join(','));
  }

  await FileSaver.instance.saveFile(
    name: fileName,
    bytes: Uint8List.fromList(utf8.encode(buffer.toString())),
    ext: 'csv',
    mimeType: MimeType.csv,
  );
  return true;
}

void _exportNotice(
    ScaffoldMessengerState messenger, bool wrote, String label) {
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(SnackBar(
    content: Text(wrote
        ? '$label exported successfully.'
        : 'No $label records to export yet.'),
    behavior: SnackBarBehavior.floating,
  ));
}

String _csvField(String value) {
  final needsQuotes = value.contains(',') ||
      value.contains('"') ||
      value.contains('\n') ||
      value.contains('\r');
  final escaped = value.replaceAll('"', '""');
  return needsQuotes ? '"$escaped"' : escaped;
}

String _csvValue(dynamic value) {
  if (value == null) return '';
  if (value is Timestamp) return value.toDate().toIso8601String();
  if (value is DateTime) return value.toIso8601String();
  if (value is List) return value.map((e) => e.toString()).join('; ');
  if (value is Map) return jsonEncode(_jsonSafe(value));
  return value.toString();
}

/// Converts Firestore values (Timestamps, GeoPoints, nested maps/lists) into
/// something `jsonEncode` can serialise for the full-backup download.
dynamic _jsonSafe(dynamic value) {
  if (value == null || value is String || value is num || value is bool) {
    return value;
  }
  if (value is Timestamp) return value.toDate().toIso8601String();
  if (value is DateTime) return value.toIso8601String();
  if (value is GeoPoint) {
    return {'lat': value.latitude, 'lng': value.longitude};
  }
  if (value is Map) {
    return {
      for (final entry in value.entries)
        entry.key.toString(): _jsonSafe(entry.value),
    };
  }
  if (value is Iterable) return [for (final item in value) _jsonSafe(item)];
  return value.toString();
}


Widget _buildWoredaBarChart(List<QueryDocumentSnapshot> docs) {
  // 1. Group data by Woreda
  Map<String, int> counts = {};
  for (var doc in docs) {
    // Make sure 'woreda' matches the field name in your Firestore
    String woreda = (doc.data() as Map<String, dynamic>?)?['woreda']?.toString() ?? 'Unknown';
    counts[woreda] = (counts[woreda] ?? 0) + 1;
  }

  // 2. Convert to list for Syncfusion
  List<ChartData> data = counts.entries
      .map((e) => ChartData(e.key, e.value.toDouble()))
      .toList();

  return SfCartesianChart(
    primaryXAxis: CategoryAxis(),
    tooltipBehavior: TooltipBehavior(enable: true),
    series: <CartesianSeries>[
      ColumnSeries<ChartData, String>(
        dataSource: data,
        xValueMapper: (ChartData d, _) => d.category,
        yValueMapper: (ChartData d, _) => d.value,
        color: Colors.blueAccent,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(5)),
        dataLabelSettings: const DataLabelSettings(isVisible: true),
      )
    ],
  );
}
Widget _buildGISMapView() {
  final bool narrow = MediaQuery.sizeOf(context).width < 700;
  return Container(
    margin: EdgeInsets.all(narrow ? 12 : 30),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(15),
      border: Border.all(color: Colors.blueGrey.shade100),
    ),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(15),
      child: StreamBuilder<QuerySnapshot>(
        stream: FirebaseFirestore.instance.collection('enterprises').snapshots(),
        builder: (context, snapshot) {
          // 1. Initial Loading State: Prevents the "No Data" flash
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 10),
                  Text("Loading GIS Data...", style: TextStyle(color: Colors.blueGrey)),
                ],
              ),
            );
          }

          // 2. Error Handling: Always good for network-dependent maps
          if (snapshot.hasError) {
            return Center(child: Text("Error loading map: ${snapshot.error}"));
          }

          // 3. Verification of Data: Only show "No Data" message if fully loaded and empty
          if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
            return const Center(
              child: Text("No Enterprise locations found in the database."),
            );
          }

          // 4. Marker Generation
          Set<Marker> markers = {};
          for (var doc in snapshot.data!.docs) {
            final data = doc.data() as Map<String, dynamic>;

            if (data['lat'] != null && data['lng'] != null) {
              // Extract coordinates safely
              double lat = (data['lat'] as num).toDouble();
              double lng = (data['lng'] as num).toDouble();
              bool isModel = data['isModel'] ?? false;

              markers.add(
                Marker(
                  markerId: MarkerId(doc.id),
                  position: LatLng(lat, lng),
                  onTap: () => _showEnterpriseDetails(data), // Reuse your existing detail dialog
                  infoWindow: InfoWindow(
                    title: data['entName'] ?? "Enterprise",
                    snippet: "Sector: ${data['sector']}",
                  ),
                  // Visual Cue: Use gold for Model Enterprises, Azure for standard
                  icon: BitmapDescriptor.defaultMarkerWithHue(
            isModel ? BitmapDescriptor.hueYellow : BitmapDescriptor.hueAzure,
                      
                  ),
                ),
              );
            }
          }

          return GoogleMap(
            initialCameraPosition: const CameraPosition(
              target: LatLng(8.9599, 38.7115), // Center on Jemo, Addis Ababa
              zoom: 14.5,
            ),
            markers: markers,
            mapType: MapType.normal,
            myLocationEnabled: true,
            zoomControlsEnabled: true,
            mapToolbarEnabled: true, // Allows users to open coordinates in Google Maps
            // Keep the map fully interactive: standard scroll, drag,
            // pinch-zoom and rotate gestures all enabled (this matches the
            // plugin's gestureScaleByMapCenter: false default), so users can
            // freely pan and re-center anywhere across Addis Ababa.
            scrollGesturesEnabled: true,
            zoomGesturesEnabled: true,
            rotateGesturesEnabled: true,
            tiltGesturesEnabled: true,
          );
        },
      ),
    ),
  );
}

} // End of Class

class ChartData {
  ChartData(this.category, this.value);
  final String category;
  final double value;
}

/// Small form that adds a sector/category tab to the active support year.
class _SectorTabDialog extends StatefulWidget {
  final String year;
  final List<String> existingTabs;

  const _SectorTabDialog({required this.year, required this.existingTabs});

  @override
  State<_SectorTabDialog> createState() => _SectorTabDialogState();
}

class _SectorTabDialogState extends State<_SectorTabDialog> {
  final _formKey = GlobalKey<FormState>();
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String? _validate(String? raw) {
    final value = (raw ?? '').trim();
    if (value.isEmpty) return 'Enter a category name';
    if (value.length > 40) return 'Keep the category name under 40 characters';
    final duplicate = widget.existingTabs
        .any((tab) => tab.trim().toLowerCase() == value.toLowerCase());
    if (duplicate) return '"$value" already has a tab for ${widget.year}';
    return null;
  }

  void _submit() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    Navigator.pop(context, _controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: Text('Add Category for ${widget.year} ዓ.ም'),
      content: Form(
        key: _formKey,
        autovalidateMode: AutovalidateMode.onUserInteraction,
        child: TextFormField(
          controller: _controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          maxLength: 40,
          decoration: const InputDecoration(
            labelText: 'Category name',
            hintText: 'e.g. Manufacturing, Services',
            prefixIcon: Icon(Icons.category_outlined, size: 20),
            counterText: '',
          ),
          validator: _validate,
          onFieldSubmitted: (_) => _submit(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel', style: TextStyle(color: Colors.blueGrey)),
        ),
        ElevatedButton(onPressed: _submit, child: const Text('Add Category')),
      ],
    );
  }
}

/// Export destinations shown from the Backup & Export settings card.
class _BackupExportDialog extends StatelessWidget {
  const _BackupExportDialog();

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: const Row(
        children: [
          Icon(Icons.cloud_download_rounded,
              color: AppPalette.primary, size: 26),
          SizedBox(width: 10),
          Expanded(
            child: Text('Backup & Export', textAlign: TextAlign.center),
          ),
        ],
      ),
      contentPadding: const EdgeInsets.fromLTRB(0, 18, 0, 0),
      content: SizedBox(
        width: AppPalette.dialogWidth(context, max: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _option(
              context,
              icon: Icons.business_rounded,
              title: 'Enterprises',
              subtitle: 'CSV of every enterprise registry record',
              value: 'enterprises',
            ),
            _option(
              context,
              icon: Icons.groups_rounded,
              title: 'Staff Directory',
              subtitle: 'CSV of registered staff accounts',
              value: 'staff',
            ),
            _option(
              context,
              icon: Icons.description_rounded,
              title: 'Support Reports',
              subtitle: 'CSV of completed field support reports',
              value: 'reports',
            ),
            const Divider(height: 1),
            _option(
              context,
              icon: Icons.backup_rounded,
              title: 'Full Backup',
              subtitle: 'JSON snapshot of enterprises, staff and reports',
              value: 'backup',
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

  Widget _option(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required String value,
  }) {
    return ListTile(
      leading: Icon(icon, color: AppPalette.primary),
      title: Text(title,
          style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Text(subtitle),
      trailing: const Icon(Icons.download_rounded, size: 20),
      onTap: () => Navigator.pop(context, value),
    );
  }
}

/// Read-only registry of the enterprise sectors used across the app, with live
/// counts from the `enterprises` collection, plus the support types recorded on
/// enterprise records. Opened from the "Sector Categories" settings card.
class _SectorSupportRegistryDialog extends StatelessWidget {
  const _SectorSupportRegistryDialog();

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: const Row(
        children: [
          Icon(Icons.category_rounded,
              color: AppPalette.primary, size: 26),
          SizedBox(width: 10),
          Expanded(
            child: Text('Sector & Support Registry',
                textAlign: TextAlign.center),
          ),
        ],
      ),
      contentPadding: const EdgeInsets.fromLTRB(0, 16, 0, 0),
      content: SizedBox(
        width: AppPalette.dialogWidth(context, max: 460),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 460),
          child: FutureBuilder<QuerySnapshot>(
            future:
                FirebaseFirestore.instance.collection('enterprises').get(),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 40),
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              if (snapshot.hasError) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 30),
                  child: Text(
                    'Could not load the registry: ${snapshot.error}',
                    style: const TextStyle(
                        fontSize: 12.5, color: Color(0xFF991B1B)),
                  ),
                );
              }

              final docs = snapshot.data?.docs ?? [];
              final sectorCounts = <String, int>{};
              final supportCounts = <String, int>{};
              for (final doc in docs) {
                final data =
                    doc.data() as Map<String, dynamic>? ?? const {};
                final sector = (data['sector'] ?? '').toString().trim();
                final key = sector.isEmpty ? 'Unspecified' : sector;
                sectorCounts[key] = (sectorCounts[key] ?? 0) + 1;
                for (final tag in gicSupportTags(data)) {
                  supportCounts[tag] = (supportCounts[tag] ?? 0) + 1;
                }
              }

              // Canonical sectors first, then any legacy/extra values found in
              // records so nothing registered is hidden from the Dean.
              final sectors = <String>[..._enterpriseSectors];
              for (final key in sectorCounts.keys) {
                if (!sectors.contains(key)) sectors.add(key);
              }
              final supports = supportCounts.keys.toList()..sort();

              return SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${docs.length} ${docs.length == 1 ? 'enterprise' : 'enterprises'} '
                      'across ${sectorCounts.length} ${sectorCounts.length == 1 ? 'sector' : 'sectors'}',
                      style: const TextStyle(
                          fontSize: 12.5, color: AppPalette.textMuted),
                    ),
                    const SizedBox(height: 14),
                    _sectionTitle('Enterprise Sectors'),
                    const SizedBox(height: 8),
                    for (final sector in sectors)
                      _registryRow(
                        label: sector,
                        count: sectorCounts[sector] ?? 0,
                        icon: Icons.category_outlined,
                      ),
                    const SizedBox(height: 16),
                    _sectionTitle('Support Types'),
                    const SizedBox(height: 8),
                    if (supports.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 6),
                        child: Text(
                          'No support types recorded yet.',
                          style: TextStyle(
                              fontSize: 12.5, color: AppPalette.textMuted),
                        ),
                      )
                    else
                      for (final support in supports)
                        _registryRow(
                          label: support,
                          count: supportCounts[support] ?? 0,
                          icon: Icons.volunteer_activism_outlined,
                        ),
                  ],
                ),
              );
            },
          ),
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

  Widget _sectionTitle(String text) {
    return Text(
      text,
      style: const TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w800,
        color: AppPalette.textPrimary,
      ),
    );
  }

  Widget _registryRow({
    required String label,
    required int count,
    required IconData icon,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppPalette.border),
      ),
      child: Row(
        children: [
          Icon(icon, size: 16, color: AppPalette.textMuted),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AppPalette.textPrimary,
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
            decoration: BoxDecoration(
              color: AppPalette.primary.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              '$count',
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                color: AppPalette.primary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
