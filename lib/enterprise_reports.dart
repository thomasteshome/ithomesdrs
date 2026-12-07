import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:excel/excel.dart' as ex;
import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import 'firestore_safe.dart';
import 'widgets/app_ui.dart';
import 'widgets/support_year_registry.dart';

/// ============================================================================
/// DYNAMIC ENTERPRISE REPORT GENERATOR
/// ----------------------------------------------------------------------------
/// Used only by the Dean Portal and Department Head Dashboard's Enterprise
/// Database views. Supports three report modes:
///   • Single Enterprise Report
///   • Periodic / Time-Based Report (weekly → custom range)
///   • Expert X Report (expert/support-person focused)
///
/// Every generated report can be exported to Excel or printed / saved as PDF.
/// ============================================================================

enum EnterpriseReportMode { single, periodic, expert }

/// Report period kinds offered in the config dialog.
enum ReportPeriodType {
  weekly,
  monthly,
  quarterly,
  semiAnnual,
  annual,
  custom,
}

const Map<ReportPeriodType, String> _periodLabels = {
  ReportPeriodType.weekly: 'Weekly',
  ReportPeriodType.monthly: 'Monthly',
  ReportPeriodType.quarterly: 'Quarterly',
  ReportPeriodType.semiAnnual: 'Semi-Annual',
  ReportPeriodType.annual: 'Annual (Support Year)',
  ReportPeriodType.custom: 'Custom Date Range',
};

const List<String> _monthNames = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];

/// A single enterprise record handed to the generator.
class ReportEnterprise {
  final String id;
  final Map<String, dynamic> data;

  ReportEnterprise({required this.id, required this.data});

  String get name => (data['entName'] ?? '').toString().trim();
  String get lmis => (data['lmis'] ?? '').toString().trim();
  String get department => (data['department'] ?? '').toString().trim();
  String get sector => (data['sector'] ?? '').toString().trim();
  String get subSector => (data['subSector'] ?? '').toString().trim();
  String get woreda => (data['woreda'] ?? '').toString().trim();
  String get representative => (data['repName'] ?? '').toString().trim();
  String get phone => (data['phone'] ?? '').toString().trim();
  String get supportYear => gicNormalizeYear(data['supportYear']);
  String get progression => gicProgressionOf(data);
  String get followUpLabel => gicFormatDate(data['lastFollowUp']);
  String get followUpRemarks =>
      (data['followUpRemarks'] ?? '').toString().trim();
  List<String> get supportProvided => gicSupportTags(data);
  List<Map<String, dynamic>> get auditHistory => gicAuditHistory(data);
  int get male => (data['maleCount'] as num?)?.toInt() ?? 0;
  int get female => (data['femaleCount'] as num?)?.toInt() ?? 0;
  int get total => male + female;
  double get capital {
    final raw = data['initialCapital'];
    if (raw is num) return raw.toDouble();
    return double.tryParse(raw?.toString() ?? '') ?? 0;
  }

  double? get currentCapital {
    final raw = data['currentCapital'];
    if (raw is num) return raw.toDouble();
    return double.tryParse(raw?.toString().trim() ?? '');
  }

  bool get isModel => data['isModel'] == true;

  String get location {
    final lat = (data['lat'] ?? '').toString();
    final lng = (data['lng'] ?? '').toString();
    if (lat.isEmpty && lng.isEmpty) return '—';
    return '$lat, $lng';
  }

  DateTime? get recordDate {
    for (final key in ['timestamp', 'updatedAt', 'createdAt']) {
      final raw = data[key];
      if (raw is Timestamp) return raw.toDate();
      if (raw is DateTime) return raw;
    }
    return null;
  }

  String get registeredLabel => _fmtDate(data['timestamp']);
  String get updatedLabel => _fmtDate(data['updatedAt']);
}

/// Year-over-year metrics embedded in a periodic / expert report.
class ReportYearComparison {
  final String activeYear;
  final String previousYear;
  final int enterprises;
  final int previousEnterprises;
  final int male;
  final int previousMale;
  final int female;
  final int previousFemale;
  final int model;
  final int previousModel;

  const ReportYearComparison({
    required this.activeYear,
    required this.previousYear,
    required this.enterprises,
    required this.previousEnterprises,
    required this.male,
    required this.previousMale,
    required this.female,
    required this.previousFemale,
    required this.model,
    required this.previousModel,
  });
}

/// A fully-resolved report ready for preview / export.
class EnterpriseReport {
  final EnterpriseReportMode mode;
  final String periodLabel;
  final String departmentLabel;
  final String supportYearLabel;
  final String? expertLabel;
  final List<ReportEnterprise> rows;
  final ReportEnterprise? single;
  final String filterSummary;
  final String preparedByName;
  final String preparedByRole;
  final String preparedByDepartment;
  final DateTime generatedAt;
  final ReportYearComparison? yearComparison;

  EnterpriseReport({
    required this.mode,
    required this.periodLabel,
    required this.departmentLabel,
    required this.supportYearLabel,
    this.expertLabel,
    required this.rows,
    this.single,
    this.filterSummary = 'None',
    this.preparedByName = '—',
    this.preparedByRole = '—',
    this.preparedByDepartment = '—',
    DateTime? generatedAt,
    this.yearComparison,
  }) : generatedAt = generatedAt ?? DateTime.now();

  String get title {
    switch (mode) {
      case EnterpriseReportMode.single:
        return 'Single Enterprise Report';
      case EnterpriseReportMode.periodic:
        return 'Periodic Enterprise Report';
      case EnterpriseReportMode.expert:
        return 'Expert X Report';
    }
  }

  int get totalOperators => rows.fold(0, (acc, r) => acc + r.total);
  int get totalMale => rows.fold(0, (acc, r) => acc + r.male);
  int get totalFemale => rows.fold(0, (acc, r) => acc + r.female);
  double get totalCapital => rows.fold(0.0, (acc, r) => acc + r.capital);

  double get totalCurrentCapital =>
      rows.fold(0.0, (acc, r) => acc + (r.currentCapital ?? 0));

  int get currentCapitalRecords =>
      rows.where((r) => r.currentCapital != null).length;
}

// ---------------------------------------------------------------------------
// Formatting helpers
// ---------------------------------------------------------------------------

String _fmtDate(dynamic raw) {
  DateTime? dt;
  if (raw is Timestamp) {
    dt = raw.toDate();
  } else if (raw is DateTime) {
    dt = raw;
  } else if (raw != null) {
    dt = DateTime.tryParse(raw.toString());
  }
  if (dt == null) return '—';
  return DateFormat('dd MMM yyyy').format(dt);
}

String _fmtMoney(num value) {
  final digits = value.round().toString();
  final buffer = StringBuffer();
  for (int i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(',');
    buffer.write(digits[i]);
  }
  return 'ETB ${buffer.toString()}';
}

String _shortDate(DateTime d) => DateFormat('dd MMM yyyy').format(d);

/// English progression label (used in Excel/PDF where Amharic glyphs may not
/// be available).
String progressionEnglish(String status) {
  final s = status.trim();
  if (s.startsWith('አዲስ')) return 'New';
  if (s.startsWith('በማደግ')) return 'Growing';
  if (s.startsWith('ሞዴል')) return 'Model';
  if (s.startsWith('የተመረቀ')) return 'Graduated';
  if (s.startsWith('ነባር')) return 'Existing/Active';
  return s.isEmpty ? 'Existing/Active' : s;
}

bool _inRange(ReportEnterprise e, DateTime start, DateTime end) {
  final d = e.recordDate;
  if (d == null) return false;
  final day = DateTime(d.year, d.month, d.day);
  return !day.isBefore(DateTime(start.year, start.month, start.day)) &&
      !day.isAfter(DateTime(end.year, end.month, end.day));
}

// ---------------------------------------------------------------------------
// Public entry point
// ---------------------------------------------------------------------------

/// Opens the report configuration dialog, then pushes the generated report
/// preview. Pass [initialEnterprise] to jump straight into a single-enterprise
/// report from a registry row action.
Future<void> showEnterpriseReportGenerator(
  BuildContext context, {
  required List<ReportEnterprise> enterprises,
  required String activeSupportYear,
  required List<String> availableYears,
  String? lockedDepartment,
  ReportEnterprise? initialEnterprise,
  required String preparedByName,
  required String preparedByRole,
  required String preparedByDepartment,
}) async {
  final report = await showDialog<EnterpriseReport>(
    context: context,
    builder: (_) => _ReportGeneratorDialog(
      enterprises: enterprises,
      activeSupportYear: activeSupportYear,
      availableYears: availableYears,
      lockedDepartment: lockedDepartment,
      initialEnterprise: initialEnterprise,
      preparedByName: preparedByName,
      preparedByRole: preparedByRole,
      preparedByDepartment: preparedByDepartment,
    ),
  );
  if (report == null || !context.mounted) return;
  await Navigator.of(context).push(
    MaterialPageRoute(builder: (_) => EnterpriseReportScreen(report: report)),
  );
}

// ---------------------------------------------------------------------------
// Configuration dialog
// ---------------------------------------------------------------------------

class _ReportGeneratorDialog extends StatefulWidget {
  final List<ReportEnterprise> enterprises;
  final String activeSupportYear;
  final List<String> availableYears;
  final String? lockedDepartment;
  final ReportEnterprise? initialEnterprise;
  final String preparedByName;
  final String preparedByRole;
  final String preparedByDepartment;

  const _ReportGeneratorDialog({
    required this.enterprises,
    required this.activeSupportYear,
    required this.availableYears,
    this.lockedDepartment,
    this.initialEnterprise,
    required this.preparedByName,
    required this.preparedByRole,
    required this.preparedByDepartment,
  });

  @override
  State<_ReportGeneratorDialog> createState() => _ReportGeneratorDialogState();
}

class _ReportGeneratorDialogState extends State<_ReportGeneratorDialog> {
  EnterpriseReportMode _mode = EnterpriseReportMode.periodic;
  ReportPeriodType _periodType = ReportPeriodType.monthly;
  bool _loadingExperts = true;

  // Department scope (Dean only).
  String _department = 'All Departments';

  // Optional pre-generation filters (periodic / expert modes).
  String _sector = 'All';
  String _subSector = 'All';
  String _woreda = 'All';
  String _progression = 'All';

  // Single-enterprise mode.
  final TextEditingController _enterpriseSearch = TextEditingController();
  ReportEnterprise? _selectedEnterprise;

  // Weekly.
  int _weekChoice = 0; // 0 last 7 days, 1 this week, 2 previous week, 3 specific
  DateTime? _weekAnchor;

  // Monthly / Quarterly / Semi-annual share a Gregorian year.
  int _calendarYear = DateTime.now().year;
  int _month = DateTime.now().month;
  int _quarter = ((DateTime.now().month - 1) ~/ 3) + 1;
  int _half = DateTime.now().month <= 6 ? 1 : 2;

  // Annual.
  late String _annualYear;

  // Custom range.
  DateTime? _customStart;
  DateTime? _customEnd;

  // Expert mode.
  List<Map<String, dynamic>> _expertLinks = [];
  String _expert = 'All Experts';
  String _expertYear = 'All Years';
  DateTime? _expertStart;
  DateTime? _expertEnd;

  @override
  void initState() {
    super.initState();
    _annualYear = (widget.activeSupportYear == allSupportYears ||
            widget.availableYears.contains(widget.activeSupportYear))
        ? widget.activeSupportYear
        : (widget.availableYears.isNotEmpty
            ? widget.availableYears.first
            : gicCurrentSupportYear().toString());
    if (widget.initialEnterprise != null) {
      _mode = EnterpriseReportMode.single;
      _selectedEnterprise = widget.initialEnterprise;
    }
    _loadExperts();
  }

  @override
  void dispose() {
    _enterpriseSearch.dispose();
    super.dispose();
  }

  Future<void> _loadExperts() async {
    final links = <Map<String, dynamic>>[];
    try {
      final plans = await FirebaseFirestore.instance
          .collection('expert_plans')
          .get();
      for (final doc in plans.docs) {
        final data = doc.data();
        links.add({
          'expertName': (data['expertName'] ?? data['submittedBy'] ?? '')
              .toString()
              .trim(),
          'department': (data['department'] ?? '').toString().trim(),
          'enterpriseId': '',
          'enterpriseName':
              (data['targetEnterprise'] ?? '').toString().trim(),
        });
      }
      final schedules = await FirebaseFirestore.instance
          .collection('expert_schedules')
          .get();
      for (final doc in schedules.docs) {
        final data = doc.data();
        links.add({
          'expertName': (data['expertName'] ?? '').toString().trim(),
          'department': (data['department'] ?? '').toString().trim(),
          'enterpriseId': (data['enterpriseId'] ?? '').toString().trim(),
          'enterpriseName':
              (data['enterpriseName'] ?? '').toString().trim(),
        });
      }
    } catch (_) {
      // Reports still work from enterprise data when expert data is missing.
    }
    if (!mounted) return;
    setState(() {
      _expertLinks = links
          .where((l) => (l['expertName'] ?? '').isNotEmpty)
          .toList();
      _loadingExperts = false;
    });
  }

  List<String> get _expertNames {
    final names = <String>{'All Experts'};
    for (final link in _expertLinks) {
      final dept = (link['department'] ?? '').toString();
      if (_scopeDept != null && !deptMatches(dept, _scopeDept)) continue;
      names.add(link['expertName'].toString());
    }
    final list = names.toList();
    list.sort((a, b) {
      if (a == 'All Experts') return -1;
      if (b == 'All Experts') return 1;
      return a.compareTo(b);
    });
    return list;
  }

  String? get _scopeDept =>
      widget.lockedDepartment ?? (_department == 'All Departments' ? null : _department);

  List<ReportEnterprise> get _departmentEnterprises {
    final scope = _scopeDept;
    if (scope == null) return widget.enterprises;
    return widget.enterprises
        .where((e) => deptMatches(e.department, scope))
        .toList();
  }

  List<ReportEnterprise> get _singleMatches {
    final q = _enterpriseSearch.text.trim().toLowerCase();
    final pool = _departmentEnterprises;
    if (q.isEmpty) return pool.take(6).toList();
    return pool
        .where((e) =>
            e.name.toLowerCase().contains(q) ||
            e.lmis.toLowerCase().contains(q))
        .take(6)
        .toList();
  }

  // --- Optional pre-generation filters (periodic / expert) ---
  List<String> _distinctValues(String Function(ReportEnterprise) pick) {
    final values = <String>{};
    for (final e in _departmentEnterprises) {
      final v = pick(e);
      if (v.isNotEmpty) values.add(v);
    }
    final list = values.toList()..sort();
    return list;
  }

  List<String> get _sectorOptions => _distinctValues((e) => e.sector);
  List<String> get _subSectorOptions => _distinctValues((e) => e.subSector);
  List<String> get _woredaOptions => _distinctValues((e) => e.woreda);

  bool _matchesProgression(ReportEnterprise e) {
    if (_progression == 'All') return true;
    final prefix = _progression.split(' ').first;
    return e.progression.startsWith(prefix);
  }

  List<ReportEnterprise> _applyFilters(Iterable<ReportEnterprise> input) {
    return input.where((e) {
      if (_sector != 'All' && e.sector != _sector) return false;
      if (_subSector != 'All' && e.subSector != _subSector) return false;
      if (_woreda != 'All' && e.woreda != _woreda) return false;
      if (!_matchesProgression(e)) return false;
      return true;
    }).toList();
  }

  String get _filterSummary {
    final parts = <String>[];
    if (_sector != 'All') parts.add('Sector: $_sector');
    if (_subSector != 'All') parts.add('Sub Sector: $_subSector');
    if (_woreda != 'All') parts.add('Woreda: $_woreda');
    if (_progression != 'All') parts.add('Progression: $_progression');
    return parts.isEmpty ? 'None' : parts.join(' · ');
  }

  // Year-over-year snapshot for the selected Support Year (annual reports).
  ReportYearComparison? _comparisonForYear(String year) {
    final int? active = int.tryParse(year);
    if (active == null) return null;
    final String previous = (active - 1).toString();
    final current =
        _applyFilters(_departmentEnterprises.where((e) => e.supportYear == year));
    final prior = _applyFilters(
        _departmentEnterprises.where((e) => e.supportYear == previous));
    int maleOf(List<ReportEnterprise> rows) =>
        rows.fold(0, (acc, e) => acc + e.male);
    int femaleOf(List<ReportEnterprise> rows) =>
        rows.fold(0, (acc, e) => acc + e.female);
    int modelOf(List<ReportEnterprise> rows) =>
        rows.where((e) => e.isModel).length;
    return ReportYearComparison(
      activeYear: year,
      previousYear: previous,
      enterprises: current.length,
      previousEnterprises: prior.length,
      male: maleOf(current),
      previousMale: maleOf(prior),
      female: femaleOf(current),
      previousFemale: femaleOf(prior),
      model: modelOf(current),
      previousModel: modelOf(prior),
    );
  }

  EnterpriseReport _buildReport({
    required EnterpriseReportMode mode,
    required String periodLabel,
    required String supportYearLabel,
    String? expertLabel,
    required List<ReportEnterprise> rows,
    ReportEnterprise? single,
    ReportYearComparison? comparison,
  }) {
    return EnterpriseReport(
      mode: mode,
      periodLabel: periodLabel,
      departmentLabel: _scopeDept ?? 'All Departments',
      supportYearLabel: supportYearLabel,
      expertLabel: expertLabel,
      rows: rows,
      single: single,
      filterSummary: _filterSummary,
      preparedByName: widget.preparedByName,
      preparedByRole: widget.preparedByRole,
      preparedByDepartment: widget.preparedByDepartment,
      yearComparison: comparison,
    );
  }

  List<int> get _calendarYears {
    final now = DateTime.now().year;
    return [for (int y = now + 1; y >= now - 6; y--) y];
  }

  (DateTime, DateTime)? _resolvePeriod() {
    final now = DateTime.now();
    switch (_periodType) {
      case ReportPeriodType.weekly:
        switch (_weekChoice) {
          case 0:
            return (now.subtract(const Duration(days: 6)), now);
          case 1:
            final monday = now.subtract(Duration(days: now.weekday - 1));
            return (monday, monday.add(const Duration(days: 6)));
          case 2:
            final monday = now
                .subtract(Duration(days: now.weekday - 1))
                .subtract(const Duration(days: 7));
            return (monday, monday.add(const Duration(days: 6)));
          default:
            final anchor = _weekAnchor;
            if (anchor == null) return null;
            final monday =
                anchor.subtract(Duration(days: anchor.weekday - 1));
            return (monday, monday.add(const Duration(days: 6)));
        }
      case ReportPeriodType.monthly:
        final start = DateTime(_calendarYear, _month, 1);
        final end = DateTime(_calendarYear, _month + 1, 0);
        return (start, end);
      case ReportPeriodType.quarterly:
        final start = DateTime(_calendarYear, (_quarter - 1) * 3 + 1, 1);
        final end = DateTime(_calendarYear, _quarter * 3 + 1, 0);
        return (start, end);
      case ReportPeriodType.semiAnnual:
        final start = DateTime(_calendarYear, _half == 1 ? 1 : 7, 1);
        final end = DateTime(_calendarYear, _half == 1 ? 7 : 1, 0);
        return (start, end);
      default:
        return null;
    }
  }

  String _periodDescription() {
    switch (_periodType) {
      case ReportPeriodType.weekly:
        final range = _resolvePeriod();
        if (range == null) return 'Week: no week selected';
        return 'Week: ${_shortDate(range.$1)} → ${_shortDate(range.$2)}';
      case ReportPeriodType.monthly:
        return 'Month: $_monthName $_calendarYear';
      case ReportPeriodType.quarterly:
        return 'Quarter: Q$_quarter $_calendarYear';
      case ReportPeriodType.semiAnnual:
        return 'Semi-Annual: ${_half == 1 ? 'Jan – Jun' : 'Jul – Dec'} $_calendarYear';
      case ReportPeriodType.annual:
        return 'Support Year: $_annualYear ዓ.ም';
      case ReportPeriodType.custom:
        if (_customStart == null || _customEnd == null) {
          return 'Custom range: select start and end dates';
        }
        return 'Custom: ${_shortDate(_customStart!)} → ${_shortDate(_customEnd!)}';
    }
  }

  String get _monthName => _monthNames[_month - 1];

  void _generate() {
    if (_mode == EnterpriseReportMode.single) {
      final chosen = _selectedEnterprise;
      if (chosen == null) {
        _snack('Please pick an enterprise for the report.');
        return;
      }
      Navigator.pop(
        context,
        _buildReport(
          mode: EnterpriseReportMode.single,
          periodLabel: 'Single enterprise record',
          supportYearLabel: chosen.supportYear.isEmpty
              ? widget.activeSupportYear
              : chosen.supportYear,
          rows: [chosen],
          single: chosen,
        ),
      );
      return;
    }

    if (_mode == EnterpriseReportMode.expert) {
      final links = _expertLinks.where((l) {
        final dept = (l['department'] ?? '').toString();
        if (_scopeDept != null && !deptMatches(dept, _scopeDept)) return false;
        if (_expert != 'All Experts' &&
            l['expertName'].toString() != _expert) {
          return false;
        }
        return true;
      }).toList();

      final ids = links
          .map((l) => (l['enterpriseId'] ?? '').toString())
          .where((v) => v.isNotEmpty)
          .toSet();
      final names = links
          .map((l) => (l['enterpriseName'] ?? '').toString().toLowerCase())
          .where((v) => v.isNotEmpty)
          .toSet();

      var rows = _departmentEnterprises.where((e) {
        if (_expert == 'All Experts') return true;
        if (ids.contains(e.id)) return true;
        return names.contains(e.name.toLowerCase());
      });

      if (_expertYear != 'All Years') {
        rows = rows.where((e) => e.supportYear == _expertYear);
      }
      if (_expertStart != null && _expertEnd != null) {
        rows = rows.where((e) => _inRange(e, _expertStart!, _expertEnd!));
      }

      Navigator.pop(
        context,
        _buildReport(
          mode: EnterpriseReportMode.expert,
          periodLabel: _expertStart != null && _expertEnd != null
              ? 'Expert support period: ${_shortDate(_expertStart!)} → ${_shortDate(_expertEnd!)}'
              : 'Expert support records (all dates)',
          supportYearLabel: _expertYear,
          expertLabel: _expert,
          rows: _applyFilters(rows),
          comparison: _expertYear == 'All Years'
              ? null
              : _comparisonForYear(_expertYear),
        ),
      );
      return;
    }

    // Periodic.
    if (_periodType == ReportPeriodType.annual) {
      final list = _applyFilters(_departmentEnterprises.where((e) =>
          _annualYear == allSupportYears || e.supportYear == _annualYear));
      Navigator.pop(
        context,
        _buildReport(
          mode: EnterpriseReportMode.periodic,
          periodLabel: _periodDescription(),
          supportYearLabel: _annualYear,
          rows: list,
          comparison: _annualYear == allSupportYears
              ? null
              : _comparisonForYear(_annualYear),
        ),
      );
      return;
    }

    final range = _resolvePeriod();
    if (range == null) {
      _snack('Please choose a complete reporting period.');
      return;
    }
    if (range.$2.isBefore(range.$1)) {
      _snack('The end date must be after the start date.');
      return;
    }
    final list = _applyFilters(
        _departmentEnterprises.where((e) => _inRange(e, range.$1, range.$2)));
    Navigator.pop(
      context,
      _buildReport(
        mode: EnterpriseReportMode.periodic,
        periodLabel: _periodDescription(),
        supportYearLabel: widget.activeSupportYear,
        rows: list,
      ),
    );
  }

  void _snack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }

  Future<void> _pickDate({
    required DateTime? current,
    required ValueChanged<DateTime> onPicked,
  }) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: current ?? now,
      firstDate: DateTime(now.year - 10),
      lastDate: DateTime(now.year + 2),
    );
    if (picked != null) setState(() => onPicked(picked));
  }

  // Side-by-side on wide screens, stacked single-column on phones.
  Widget _twoUp(Widget first, Widget second) {
    if (MediaQuery.sizeOf(context).width < 600) {
      return Column(
        children: [first, const SizedBox(height: 12), second],
      );
    }
    return Row(
      children: [
        Expanded(child: first),
        const SizedBox(width: 12),
        Expanded(child: second),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final bool compact = size.width < 600;
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      insetPadding: EdgeInsets.symmetric(
          horizontal: compact ? 8 : 24, vertical: compact ? 12 : 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 600,
          maxHeight: size.height * 0.92,
        ),
        child: Column(
          children: [
            // Header
            Container(
              padding: const EdgeInsets.fromLTRB(22, 18, 14, 18),
              decoration: const BoxDecoration(
                color: Color(0xFFF8FAFC),
                borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
                border: Border(bottom: BorderSide(color: Color(0xFFE2E8F0))),
              ),
              child: Row(
                children: [
                  IconBubble(
                      icon: Icons.summarize_outlined,
                      color: AppPalette.primary,
                      size: 40),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Generate Report',
                            style: TextStyle(
                                fontSize: 18, fontWeight: FontWeight.w800)),
                        Text('Enterprise Database · Gofa Industrial College',
                            style: TextStyle(
                                fontSize: 11.5, color: Color(0xFF64748B))),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                    tooltip: 'Close',
                  ),
                ],
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(22),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SegmentedButton<EnterpriseReportMode>(
                      segments: const [
                        ButtonSegment(
                            value: EnterpriseReportMode.single,
                            label: Text('Single Enterprise'),
                            icon: Icon(Icons.business_rounded, size: 16)),
                        ButtonSegment(
                            value: EnterpriseReportMode.periodic,
                            label: Text('Periodic'),
                            icon: Icon(Icons.date_range_rounded, size: 16)),
                        ButtonSegment(
                            value: EnterpriseReportMode.expert,
                            label: Text('Expert X'),
                            icon: Icon(Icons.person_search_rounded, size: 16)),
                      ],
                      selected: {_mode},
                      onSelectionChanged: (s) => setState(() => _mode = s.first),
                      showSelectedIcon: false,
                      style: const ButtonStyle(visualDensity: VisualDensity.compact),
                    ),
                    const SizedBox(height: 18),

                    if (_mode == EnterpriseReportMode.single)
                      _buildSingleSection()
                    else if (_mode == EnterpriseReportMode.periodic)
                      _buildPeriodicSection()
                    else
                      _buildExpertSection(),

                    if (_mode != EnterpriseReportMode.single) ...[
                      const SizedBox(height: 18),
                      _buildFiltersSection(),
                      const SizedBox(height: 18),
                      _buildDepartmentSection(),
                    ],
                  ],
                ),
              ),
            ),
            Container(
              padding: EdgeInsets.all(compact ? 12 : 18),
              decoration: const BoxDecoration(
                color: Color(0xFFF8FAFC),
                borderRadius: BorderRadius.vertical(bottom: Radius.circular(20)),
                border: Border(top: BorderSide(color: Color(0xFFE2E8F0))),
              ),
              child: compact
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          _mode == EnterpriseReportMode.single
                              ? 'Full details & current standing of one enterprise.'
                              : _mode == EnterpriseReportMode.expert
                                  ? 'Expert coverage, progression & operator totals.'
                                  : _periodDescription(),
                          style: const TextStyle(
                              fontSize: 12, color: Color(0xFF64748B)),
                        ),
                        const SizedBox(height: 10),
                        GradientButton(
                          label: 'Generate',
                          icon: Icons.auto_awesome_rounded,
                          height: 46,
                          fontSize: 13,
                          onPressed: _generate,
                        ),
                      ],
                    )
                  : Row(
                      children: [
                        Expanded(
                          child: Text(
                            _mode == EnterpriseReportMode.single
                                ? 'Full details & current standing of one enterprise.'
                                : _mode == EnterpriseReportMode.expert
                                    ? 'Expert coverage, progression & operator totals.'
                                    : _periodDescription(),
                            style: const TextStyle(
                                fontSize: 12, color: Color(0xFF64748B)),
                          ),
                        ),
                        GradientButton(
                          label: 'Generate',
                          icon: Icons.auto_awesome_rounded,
                          width: 150,
                          height: 44,
                          fontSize: 13,
                          onPressed: _generate,
                        ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFiltersSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Optional filters',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            _filterDropdown(
              label: 'Sector',
              icon: Icons.category_outlined,
              value: _sector,
              options: _sectorOptions,
              onChanged: (v) => setState(() => _sector = v ?? 'All'),
            ),
            _filterDropdown(
              label: 'Sub Sector',
              icon: Icons.account_tree_outlined,
              value: _subSector,
              options: _subSectorOptions,
              onChanged: (v) => setState(() => _subSector = v ?? 'All'),
            ),
            _filterDropdown(
              label: 'Woreda',
              icon: Icons.map_outlined,
              value: _woreda,
              options: _woredaOptions,
              onChanged: (v) => setState(() => _woreda = v ?? 'All'),
            ),
            _filterDropdown(
              label: 'Progression Status',
              icon: Icons.timeline_rounded,
              value: gicProgressionStatuses.contains(_progression)
                  ? _progression
                  : 'All',
              options: gicProgressionStatuses,
              onChanged: (v) => setState(() => _progression = v ?? 'All'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _filterDropdown({
    required String label,
    required IconData icon,
    required String value,
    required List<String> options,
    required ValueChanged<String?> onChanged,
  }) {
    final items = <String>['All', ...options];
    final bool veryNarrow = MediaQuery.sizeOf(context).width < 380;
    return SizedBox(
      width: veryNarrow ? double.infinity : 280,
      child: DropdownButtonFormField<String>(
        initialValue: items.contains(value) ? value : 'All',
        isExpanded: true,
        decoration: appInputDecoration(label: label, icon: icon),
        items: [
          for (final option in items)
            DropdownMenuItem(
              value: option,
              child: Text(option == 'All' ? 'All' : option,
                  overflow: TextOverflow.ellipsis,
                  style: gicAmharicStyle.copyWith(fontSize: 13)),
            ),
        ],
        onChanged: onChanged,
      ),
    );
  }

  Widget _buildDepartmentSection() {
    if (widget.lockedDepartment != null) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFFEFF6FF),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFFBFDBFE)),
        ),
        child: Row(
          children: [
            const Icon(Icons.account_tree_outlined,
                size: 18, color: Color(0xFF1D4ED8)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Reports are scoped to your department: ${widget.lockedDepartment}',
                style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF1D4ED8)),
              ),
            ),
          ],
        ),
      );
    }
    return Row(
      children: [
        if (MediaQuery.sizeOf(context).width >= 600) ...[
          const Text('Department scope',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
          const SizedBox(width: 14),
        ],
        Expanded(
          child: DropdownButtonFormField<String>(
            initialValue: _department,
            isExpanded: true,
            decoration: appInputDecoration(
                label: 'Owning Department',
                icon: Icons.account_tree_outlined),
            items: [
              const DropdownMenuItem(
                  value: 'All Departments', child: Text('All Departments')),
              for (final dept in _collegeDepartmentOptions(widget.enterprises))
                DropdownMenuItem(value: dept, child: Text(dept)),
            ],
            onChanged: (v) {
              setState(() {
                _department = v ?? 'All Departments';
                _selectedEnterprise = null;
              });
            },
          ),
        ),
      ],
    );
  }

  Widget _buildSingleSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Search the enterprise to report on',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
        const SizedBox(height: 8),
        TextField(
          controller: _enterpriseSearch,
          decoration: appInputDecoration(
                  label: 'Search by Enterprise Name or LMIS #',
                  icon: Icons.search)
              .copyWith(suffixIcon: _enterpriseSearch.text.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () => setState(() {
                        _enterpriseSearch.clear();
                        _selectedEnterprise = null;
                      }))),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 10),
        if (_singleMatches.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text('No matching enterprises in scope.',
                style: TextStyle(color: Colors.blueGrey, fontSize: 12.5)),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final e in _singleMatches)
                ChoiceChip(
                  selected: _selectedEnterprise?.id == e.id,
                  label: Text('${e.name}${e.lmis.isEmpty ? '' : ' · ${e.lmis}'}',
                      style: const TextStyle(fontSize: 12)),
                  onSelected: (_) => setState(() => _selectedEnterprise = e),
                ),
            ],
          ),
        if (_selectedEnterprise != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFFF0FDF4),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFBBF7D0)),
            ),
            child: Row(
              children: [
                const Icon(Icons.check_circle,
                    size: 18, color: Color(0xFF16A34A)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${_selectedEnterprise!.name} · ${_selectedEnterprise!.department.isEmpty ? 'No department' : _selectedEnterprise!.department}',
                    style: const TextStyle(
                        fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildPeriodicSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DropdownButtonFormField<ReportPeriodType>(
          initialValue: _periodType,
          isExpanded: true,
          decoration: appInputDecoration(
              label: 'Report Period', icon: Icons.date_range_rounded),
          items: [
            for (final type in ReportPeriodType.values)
              DropdownMenuItem(
                  value: type, child: Text(_periodLabels[type] ?? '')),
          ],
          onChanged: (v) => setState(
              () => _periodType = v ?? ReportPeriodType.monthly),
        ),
        const SizedBox(height: 14),
        if (_periodType == ReportPeriodType.weekly) ...[
          DropdownButtonFormField<int>(
            initialValue: _weekChoice,
            isExpanded: true,
            decoration: appInputDecoration(
                label: 'Week', icon: Icons.view_week_rounded),
            items: const [
              DropdownMenuItem(value: 0, child: Text('Last 7 days')),
              DropdownMenuItem(value: 1, child: Text('This week (Mon – Sun)')),
              DropdownMenuItem(value: 2, child: Text('Previous week')),
              DropdownMenuItem(value: 3, child: Text('Specific week')),
            ],
            onChanged: (v) => setState(() => _weekChoice = v ?? 0),
          ),
          if (_weekChoice == 3) ...[
            const SizedBox(height: 12),
            _datePickerTile(
              label: 'Pick any day in the week',
              value: _weekAnchor,
              onTap: () => _pickDate(
                  current: _weekAnchor, onPicked: (d) => _weekAnchor = d),
            ),
          ],
        ] else if (_periodType == ReportPeriodType.monthly) ...[
          _twoUp(
            DropdownButtonFormField<int>(
              initialValue: _month,
              isExpanded: true,
              decoration: appInputDecoration(
                  label: 'Month', icon: Icons.calendar_month_rounded),
              items: [
                for (int m = 1; m <= 12; m++)
                  DropdownMenuItem(value: m, child: Text(_monthNames[m - 1])),
              ],
              onChanged: (v) => setState(() => _month = v ?? 1),
            ),
            _yearDropdown(),
          ),
        ] else if (_periodType == ReportPeriodType.quarterly) ...[
          _twoUp(
            DropdownButtonFormField<int>(
              initialValue: _quarter,
              isExpanded: true,
              decoration: appInputDecoration(
                  label: 'Quarter', icon: Icons.stacked_bar_chart_rounded),
              items: [
                for (int q = 1; q <= 4; q++)
                  DropdownMenuItem(value: q, child: Text('Q$q')),
              ],
              onChanged: (v) => setState(() => _quarter = v ?? 1),
            ),
            _yearDropdown(),
          ),
        ] else if (_periodType == ReportPeriodType.semiAnnual) ...[
          _twoUp(
            DropdownButtonFormField<int>(
              initialValue: _half,
              isExpanded: true,
              decoration: appInputDecoration(
                  label: 'Semester', icon: Icons.date_range_rounded),
              items: const [
                DropdownMenuItem(
                    value: 1, child: Text('Semester 1 (Jan – Jun)')),
                DropdownMenuItem(
                    value: 2, child: Text('Semester 2 (Jul – Dec)')),
              ],
              onChanged: (v) => setState(() => _half = v ?? 1),
            ),
            _yearDropdown(),
          ),
        ] else if (_periodType == ReportPeriodType.annual) ...[
          DropdownButtonFormField<String>(
            initialValue: _annualYear == allSupportYears ||
                    widget.availableYears.contains(_annualYear)
                ? _annualYear
                : widget.activeSupportYear,
            isExpanded: true,
            decoration: appInputDecoration(
                label: 'Support Year (ዓ.ም)',
                icon: Icons.calendar_month_rounded),
            items: [
              const DropdownMenuItem(
                  value: allSupportYears, child: Text('All Years')),
              for (final year in widget.availableYears)
                DropdownMenuItem(value: year, child: Text('$year ዓ.ም')),
            ],
            onChanged: (v) => setState(() => _annualYear = v ?? _annualYear),
          ),
        ] else ...[
          _twoUp(
            _datePickerTile(
              label: 'Start Date',
              value: _customStart,
              onTap: () => _pickDate(
                  current: _customStart,
                  onPicked: (d) => _customStart = d),
            ),
            _datePickerTile(
              label: 'End Date',
              value: _customEnd,
              onTap: () =>
                  _pickDate(current: _customEnd, onPicked: (d) => _customEnd = d),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildExpertSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_loadingExperts)
          const LinearProgressIndicator(minHeight: 3)
        else
          DropdownButtonFormField<String>(
            initialValue: _expertNames.contains(_expert) ? _expert : 'All Experts',
            isExpanded: true,
            decoration: appInputDecoration(
                label: 'Expert / Support Person',
                icon: Icons.person_search_rounded),
            items: [
              for (final name in _expertNames)
                DropdownMenuItem(
                    value: name,
                    child: Text(name, overflow: TextOverflow.ellipsis)),
            ],
            onChanged: (v) => setState(() => _expert = v ?? 'All Experts'),
          ),
        const SizedBox(height: 14),
        DropdownButtonFormField<String>(
          initialValue: _expertYear == allSupportYears ||
                  widget.availableYears.contains(_expertYear)
              ? _expertYear
              : 'All Years',
          isExpanded: true,
          decoration: appInputDecoration(
              label: 'Support Year (optional)',
              icon: Icons.calendar_month_rounded),
          items: [
            const DropdownMenuItem(value: 'All Years', child: Text('All Years')),
            for (final year in widget.availableYears)
              DropdownMenuItem(value: year, child: Text('$year ዓ.ም')),
          ],
          onChanged: (v) => setState(() => _expertYear = v ?? 'All Years'),
        ),
        const SizedBox(height: 14),
        _twoUp(
          _datePickerTile(
            label: 'From (optional)',
            value: _expertStart,
            onTap: () =>
                _pickDate(current: _expertStart, onPicked: (d) => _expertStart = d),
          ),
          _datePickerTile(
            label: 'To (optional)',
            value: _expertEnd,
            onTap: () =>
                _pickDate(current: _expertEnd, onPicked: (d) => _expertEnd = d),
          ),
        ),
      ],
    );
  }

  Widget _yearDropdown() {
    return DropdownButtonFormField<int>(
      initialValue: _calendarYear,
      isExpanded: true,
      decoration: appInputDecoration(label: 'Year', icon: Icons.event_rounded),
      items: [
        for (final year in _calendarYears)
          DropdownMenuItem(value: year, child: Text('$year')),
      ],
      onChanged: (v) => setState(() => _calendarYear = v ?? _calendarYear),
    );
  }

  Widget _datePickerTile({
    required String label,
    required DateTime? value,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          prefixIcon: const Icon(Icons.event_rounded, size: 20),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
        ),
        child: Text(value == null ? 'Select date' : _shortDate(value),
            style: TextStyle(
                fontSize: 13,
                color: value == null ? Colors.blueGrey : Colors.black87)),
      ),
    );
  }
}

List<String> _collegeDepartmentOptions(List<ReportEnterprise> enterprises) {
  final depts = <String>{
    'ከ/ግብርና', 'ኮብል ንጣፍ', 'እንጨት', 'ልብስ ስፌት', 'ዳቦ እና ኬክ',
    'እንጨት እና ብረታ ብረት', 'ንግድ', 'አገልግሎት', 'ዳቦ ሽያጭ',
    'ኮንስትራክሽን', 'ብሎኬት ማምረት', 'ደ/ም/ዝ',
  };
  for (final e in enterprises) {
    if (e.department.isNotEmpty) depts.add(e.department);
  }
  final list = depts.toList()..sort();
  return list;
}

// ---------------------------------------------------------------------------
// Report preview screen
// ---------------------------------------------------------------------------

class EnterpriseReportScreen extends StatelessWidget {
  final EnterpriseReport report;

  const EnterpriseReportScreen({super.key, required this.report});

  @override
  Widget build(BuildContext context) {
    final bool compact = MediaQuery.sizeOf(context).width < 700;
    return Scaffold(
      backgroundColor: const Color(0xFFF1F5F9),
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        title: Text(report.title,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: Color(0xFF0F172A))),
        actions: [
          if (compact) ...[
            IconButton(
              tooltip: 'Export to Excel',
              onPressed: () => exportEnterpriseReportExcel(report),
              icon: const Icon(Icons.file_download_outlined),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: IconButton(
                tooltip: 'Print / Save as PDF',
                onPressed: () => printEnterpriseReportPdf(report),
                icon: const Icon(Icons.print_rounded),
              ),
            ),
          ] else ...[
            TextButton.icon(
              onPressed: () => exportEnterpriseReportExcel(report),
              icon: const Icon(Icons.file_download_outlined),
              label: const Text('Export to Excel'),
            ),
            const SizedBox(width: 6),
            Padding(
              padding: const EdgeInsets.only(right: 14),
              child: GradientButton(
                label: 'Print / PDF',
                icon: Icons.print_rounded,
                width: 140,
                height: 40,
                fontSize: 12.5,
                onPressed: () => printEnterpriseReportPdf(report),
              ),
            ),
          ],
        ],
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.all(AppPalette.isMobile(context) ? 12 : 24),
          child: Container(
            width: double.infinity,
            constraints: const BoxConstraints(maxWidth: 1050),
            padding: EdgeInsets.all(AppPalette.isMobile(context) ? 16 : 28),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              boxShadow: [
                BoxShadow(
                    color: Colors.black.withValues(alpha: 0.06),
                    blurRadius: 16,
                    offset: const Offset(0, 6)),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _reportHeader(),
                const SizedBox(height: 14),
                _signOffBanner(),
                const SizedBox(height: 18),
                if (report.mode == EnterpriseReportMode.single)
                  _singleBody()
                else if (report.rows.isEmpty)
                  EnterpriseRegistryEmptyState(
                    title: 'No enterprises match this report',
                    subtitle:
                        'No records matched the selected period and filters. Go back, adjust the dates or filters, and generate the report again.',
                  )
                else ...[
                  _kpiSection(),
                  const SizedBox(height: 16),
                  if (report.mode == EnterpriseReportMode.expert)
                    _expertSummary(),
                  _enterpriseTable(),
                ],
                const SizedBox(height: 20),
                const Divider(),
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Icon(Icons.verified_outlined,
                        size: 14, color: Color(0xFF94A3B8)),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Generated by GIC EFOMIS · ${DateFormat('dd MMM yyyy · HH:mm').format(report.generatedAt)}',
                        style: const TextStyle(
                            fontSize: 10.5, color: Color(0xFF94A3B8)),
                      ),
                    ),
                    Text('${report.rows.length} record(s)',
                        style: const TextStyle(
                            fontSize: 10.5, color: Color(0xFF94A3B8))),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _reportHeader() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            const Color(0xFF0D47A1).withValues(alpha: 0.06),
            const Color(0xFF0D9488).withValues(alpha: 0.06),
          ],
        ),
        borderRadius: BorderRadius.circular(12),
        border:
            Border.all(color: const Color(0xFF0D47A1).withValues(alpha: 0.25)),
      ),
      child: Column(
        children: [
          Text('ጎፋ ኢንዱስትሪያል ኮሌጅ',
              style: gicAmharicStyle.copyWith(
                  fontSize: 21,
                  fontWeight: FontWeight.w800,
                  color: const Color(0xFF0D47A1))),
          Text('Gofa Industrial College · Enterprise Database',
              style: TextStyle(
                  fontSize: 11.5, color: Colors.blueGrey.shade600)),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0xFF0D47A1),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(report.title,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w700)),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 18,
            runSpacing: 6,
            alignment: WrapAlignment.center,
            children: [
              _scopeItem(Icons.date_range_rounded, report.periodLabel),
              _scopeItem(Icons.account_tree_outlined, report.departmentLabel),
              _scopeItem(Icons.calendar_month_rounded,
                  'Support Year: ${report.supportYearLabel}'),
              if (report.expertLabel != null)
                _scopeItem(Icons.person_search_rounded, report.expertLabel!),
            ],
          ),
        ],
      ),
    );
  }

  // Official prepared-by / sign-off block.
  Widget _signOffBanner() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Wrap(
        spacing: 22,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const Text('Prepared by:',
              style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF64748B))),
          _scopeItem(Icons.person_outline_rounded, report.preparedByName),
          _scopeItem(Icons.badge_outlined, report.preparedByRole),
          _scopeItem(Icons.account_tree_outlined,
              report.preparedByDepartment.isEmpty
                  ? 'No department'
                  : report.preparedByDepartment),
          _scopeItem(Icons.event_available_outlined,
              DateFormat('dd MMM yyyy · HH:mm').format(report.generatedAt)),
        ],
      ),
    );
  }

  Widget _scopeItem(IconData icon, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: const Color(0xFF0F766E)),
        const SizedBox(width: 5),
        Text(label,
            style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFF334155))),
      ],
    );
  }

  Widget _singleBody() {
    final e = report.single!;
    final now = DateFormat('dd MMM yyyy · HH:mm').format(DateTime.now());
    final rows = <List<String>>[
      ['LMIS #', e.lmis.isEmpty ? '—' : e.lmis],
      ['Enterprise Name', e.name.isEmpty ? '—' : e.name],
      ['Representative', (e.data['repName'] ?? '—').toString()],
      ['Phone', (e.data['phone'] ?? '—').toString()],
      ['Sector', (e.data['sector'] ?? '—').toString()],
      ['Sub Sector', (e.data['subSector'] ?? '—').toString()],
      ['Initial Capital (ETB)', _fmtMoney(e.capital)],
      [
        'Current Capital / Avg. Monthly Income (ETB)',
        e.currentCapital == null ? '—' : _fmtMoney(e.currentCapital!)
      ],
      ['Woreda', (e.data['woreda'] ?? '—').toString()],
      ['Enterprise Location', e.location],
      ['Owning Department', e.department.isEmpty ? '—' : e.department],
      ['Support Year', e.supportYear.isEmpty ? '—' : '${e.supportYear} ዓ.ም'],
      [
        'Support Provided',
        e.supportProvided.isEmpty ? '—' : e.supportProvided.join(', ')
      ],
      ['Progression Status (ቆይታ)', e.progression],
      ['Model Enterprise', e.isModel ? 'Yes' : 'No'],
      ['Last Follow-Up Date', e.followUpLabel],
      [
        'Follow-Up Remarks',
        e.followUpRemarks.isEmpty ? '—' : e.followUpRemarks
      ],
      ['Registered', e.registeredLabel],
      ['Last Updated', e.updatedLabel],
      ['Report Generated', now],
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 14,
          runSpacing: 14,
          children: [
            _metric(Icons.trending_up_rounded, 'Progression Status',
                gicProgressionOf(e.data), gicProgressionColor(e.progression)),
            _metric(Icons.star_rounded, 'Model Enterprise',
                e.isModel ? 'Yes' : 'No',
                e.isModel ? const Color(0xFFD97706) : const Color(0xFF64748B)),
            _metric(Icons.groups_rounded, 'Operators (ድ)',
                '${e.total}', const Color(0xFF2563EB)),
            _metric(
                Icons.payments_outlined,
                'Current Capital',
                e.currentCapital == null
                    ? '—'
                    : _fmtMoney(e.currentCapital!),
                const Color(0xFF0F766E)),
          ],
        ),
        const SizedBox(height: 18),
        const _SectionHeading('Enterprise Details & Current Standing'),
        const SizedBox(height: 8),
        Container(
          decoration: BoxDecoration(
            border: Border.all(color: const Color(0xFFE2E8F0)),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Column(
            children: [
              for (int i = 0; i < rows.length; i++)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                  decoration: BoxDecoration(
                    color: i.isEven ? const Color(0xFFF8FAFC) : Colors.white,
                    border: Border(
                        bottom: BorderSide(
                            color: const Color(0xFFE2E8F0),
                            width: i == rows.length - 1 ? 0 : 1)),
                  ),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 200,
                        child: Text(rows[i][0],
                            style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF475569))),
                      ),
                      Expanded(
                        child: Text(rows[i][1],
                            style: gicAmharicStyle.copyWith(
                                fontSize: 12.5,
                                color: const Color(0xFF0F172A))),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        const _SectionHeading('Operator Breakdown'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 14,
          runSpacing: 14,
          children: [
            _metric(Icons.male_rounded, 'Male (ወ)', '${e.male}',
                const Color(0xFF2563EB)),
            _metric(Icons.female_rounded, 'Female (ሴ)', '${e.female}',
                const Color(0xFFDB2777)),
            _metric(Icons.groups_rounded, 'Total (ድ)', '${e.total}',
                const Color(0xFF0D9488)),
          ],
        ),
        const SizedBox(height: 18),
        gicProgressionBadge(gicProgressionOf(e.data)),
        if (e.supportProvided.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final tag in e.supportProvided) gicSupportTag(tag),
            ],
          ),
        ],
        const SizedBox(height: 18),
        const _SectionHeading('Recent Status Update History'),
        const SizedBox(height: 8),
        if (e.auditHistory.isEmpty)
          const Text('No status changes recorded yet.',
              style: TextStyle(fontSize: 12, color: Color(0xFF64748B)))
        else
          Container(
            decoration: BoxDecoration(
              border: Border.all(color: const Color(0xFFE2E8F0)),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              children: [
                for (final entry in e.auditHistory.reversed.take(5))
                  Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.history_rounded,
                            size: 14, color: Color(0xFF0D9488)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            (entry['field'] ?? '') == 'created'
                                ? 'Record created · ${entry['to'] ?? ''}'
                                : '${entry['field'] ?? 'update'}: ${entry['from'] ?? '—'} → ${entry['to'] ?? '—'}',
                            style: gicAmharicStyle.copyWith(
                                fontSize: 12, color: const Color(0xFF334155)),
                          ),
                        ),
                        Text(
                          '${entry['by'] ?? 'unknown'}\n${gicFormatDate(entry['at'])}',
                          textAlign: TextAlign.right,
                          style: const TextStyle(
                              fontSize: 10.5, color: Color(0xFF64748B)),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _kpiSection() {
    final comparison = report.yearComparison;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 14,
          runSpacing: 14,
          children: [
            _metric(Icons.business_rounded, 'Total Enterprises',
                '${report.rows.length}', const Color(0xFF2563EB)),
            _metric(Icons.payments_outlined, 'Total Initial Capital',
                _fmtMoney(report.totalCapital), const Color(0xFF7C3AED)),
            _metric(Icons.savings_outlined, 'Total Current Capital',
                _fmtMoney(report.totalCurrentCapital),
                const Color(0xFF0F766E)),
            _metric(Icons.male_rounded, 'Male (ወ)', '${report.totalMale}',
                const Color(0xFF0891B2)),
            _metric(Icons.female_rounded, 'Female (ሴ)', '${report.totalFemale}',
                const Color(0xFFDB2777)),
            _metric(Icons.groups_rounded, 'Total Operators (ድ)',
                '${report.totalOperators}', const Color(0xFF0D9488)),
          ],
        ),
        const SizedBox(height: 12),
        const Text('Progression status breakdown',
            style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: Color(0xFF64748B))),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final entry in _breakdown(report.rows))
              gicProgressionBadge('${entry.key} · ${entry.value}'),
          ],
        ),
        if (report.filterSummary != 'None') ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Icon(Icons.filter_alt_outlined,
                  size: 14, color: Color(0xFF64748B)),
              Text('Filters: ${report.filterSummary}',
                  style: const TextStyle(
                      fontSize: 11.5, color: Color(0xFF475569))),
            ],
          ),
        ],
        if (comparison != null) ...[
          const SizedBox(height: 12),
          SupportYearComparisonStrip(
            activeYear: comparison.activeYear,
            previousYear: comparison.previousYear,
            enterprises: comparison.enterprises,
            previousEnterprises: comparison.previousEnterprises,
            male: comparison.male,
            previousMale: comparison.previousMale,
            female: comparison.female,
            previousFemale: comparison.previousFemale,
            total: comparison.male + comparison.female,
            previousTotal: comparison.previousMale + comparison.previousFemale,
            model: comparison.model,
            previousModel: comparison.previousModel,
          ),
        ],
      ],
    );
  }

  Widget _expertSummary() {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.person_search_rounded,
                  size: 20, color: Color(0xFF0D9488)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Expert: ${report.expertLabel ?? 'All Experts'}',
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w800),
                ),
              ),
              Text('Enterprises covered: ${report.rows.length}',
                  style: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w700)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _enterpriseTable() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionHeading('Enterprise Records'),
        const SizedBox(height: 8),
        Container(
          decoration: BoxDecoration(
            border: Border.all(color: const Color(0xFFE2E8F0)),
            borderRadius: BorderRadius.circular(10),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                headingRowColor:
                    WidgetStateProperty.all(const Color(0xFFF1F5F9)),
                columnSpacing: 18,
                columns: const [
                  DataColumn(label: Text('#', style: TextStyle(fontWeight: FontWeight.bold))),
                  DataColumn(label: Text('LMIS #', style: TextStyle(fontWeight: FontWeight.bold))),
                  DataColumn(label: Text('Enterprise Name', style: TextStyle(fontWeight: FontWeight.bold))),
                  DataColumn(label: Text('Sector', style: TextStyle(fontWeight: FontWeight.bold))),
                  DataColumn(label: Text('Department', style: TextStyle(fontWeight: FontWeight.bold))),
                  DataColumn(label: Text('ወ / Male', style: TextStyle(fontWeight: FontWeight.bold)), numeric: true),
                  DataColumn(label: Text('ሴ / Female', style: TextStyle(fontWeight: FontWeight.bold)), numeric: true),
                  DataColumn(label: Text('ድ / Total', style: TextStyle(fontWeight: FontWeight.bold)), numeric: true),
                  DataColumn(label: Text('ቆይታ / Progression', style: TextStyle(fontWeight: FontWeight.bold))),
                  DataColumn(label: Text('Support Year', style: TextStyle(fontWeight: FontWeight.bold))),
                  DataColumn(label: Text('Representative', style: TextStyle(fontWeight: FontWeight.bold))),
                  DataColumn(label: Text('Phone', style: TextStyle(fontWeight: FontWeight.bold))),
                  DataColumn(label: Text('Woreda', style: TextStyle(fontWeight: FontWeight.bold))),
                ],
                rows: report.rows.asMap().entries.map((entry) {
                  final i = entry.key;
                  final e = entry.value;
                  return DataRow(cells: [
                    DataCell(Text('${i + 1}')),
                    DataCell(Text(e.lmis.isEmpty ? '—' : e.lmis)),
                    DataCell(Text(e.name,
                        style: const TextStyle(fontWeight: FontWeight.w600))),
                    DataCell(Text((e.data['sector'] ?? '—').toString())),
                    DataCell(Text(e.department.isEmpty ? '—' : e.department)),
                    DataCell(Text('${e.male}')),
                    DataCell(Text('${e.female}')),
                    DataCell(Text('${e.total}',
                        style: const TextStyle(fontWeight: FontWeight.bold))),
                    DataCell(gicProgressionBadge(e.progression)),
                    DataCell(Text(e.supportYear.isEmpty ? '—' : e.supportYear)),
                    DataCell(Text((e.data['repName'] ?? '—').toString())),
                    DataCell(Text((e.data['phone'] ?? '—').toString())),
                    DataCell(Text((e.data['woreda'] ?? '—').toString())),
                  ]);
                }).toList(),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            _summaryPill('Records: ${report.rows.length}'),
            _summaryPill('Initial Capital: ${_fmtMoney(report.totalCapital)}'),
            _summaryPill('ወ ${report.totalMale} · ሴ ${report.totalFemale} · ድ ${report.totalOperators}'),
            for (final entry in _breakdown(report.rows))
              gicProgressionBadge('${entry.key} · ${entry.value}'),
          ],
        ),
      ],
    );
  }

  List<MapEntry<String, int>> _breakdown(List<ReportEnterprise> rows) {
    return [
      for (final status in gicProgressionStatuses)
        MapEntry(
          status,
          rows.where((r) => r.progression == status).length,
        ),
    ];
  }

  Widget _summaryPill(String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: const Color(0xFFF1F5F9),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFCBD5E1)),
      ),
      child: Text(label,
          style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: Color(0xFF334155))),
    );
  }

  Widget _metric(IconData icon, String label, String value, Color color) {
    return Container(
      constraints: const BoxConstraints(minWidth: 168),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 15, color: color),
              const SizedBox(width: 6),
              Flexible(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: color)),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Text(value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 16, fontWeight: FontWeight.w800, color: color)),
        ],
      ),
    );
  }
}

class _SectionHeading extends StatelessWidget {
  final String text;
  const _SectionHeading(this.text);

  @override
  Widget build(BuildContext context) {
    return Text(text,
        style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w800,
            color: Color(0xFF0F172A)));
  }
}

// ---------------------------------------------------------------------------
// Excel export
// ---------------------------------------------------------------------------

Future<void> exportEnterpriseReportExcel(EnterpriseReport report) async {
  final excel = ex.Excel.createExcel();
  final sheet = excel['Enterprise_Report'];
  excel.delete('Sheet1');

  void blank() => sheet.appendRow([ex.TextCellValue('')]);

  sheet.appendRow([ex.TextCellValue('Gofa Industrial College (GIC)')]);
  sheet.appendRow([ex.TextCellValue(report.title)]);
  sheet.appendRow([ex.TextCellValue('Period: ${report.periodLabel}')]);
  sheet.appendRow([ex.TextCellValue('Department Scope: ${report.departmentLabel}')]);
  sheet.appendRow([ex.TextCellValue('Support Year: ${report.supportYearLabel}')]);
  sheet.appendRow([ex.TextCellValue('Filters: ${report.filterSummary}')]);
  if (report.expertLabel != null) {
    sheet.appendRow([ex.TextCellValue('Expert: ${report.expertLabel}')]);
  }
  sheet.appendRow([
    ex.TextCellValue('Prepared By: ${report.preparedByName}')
  ]);
  sheet.appendRow([
    ex.TextCellValue('Role: ${report.preparedByRole}'),
    ex.TextCellValue('Department: ${report.preparedByDepartment}')
  ]);
  sheet.appendRow([
    ex.TextCellValue('Generated: ${DateFormat('dd MMM yyyy HH:mm').format(report.generatedAt)}')
  ]);
  final comparison = report.yearComparison;
  if (comparison != null) {
    sheet.appendRow([
      ex.TextCellValue('Year-over-Year'),
      ex.TextCellValue('${comparison.previousYear} -> ${comparison.activeYear}'),
    ]);
    sheet.appendRow([
      ex.TextCellValue('Enterprises'),
      ex.TextCellValue('${comparison.previousEnterprises} -> ${comparison.enterprises}'),
      ex.TextCellValue('Male'),
      ex.TextCellValue('${comparison.previousMale} -> ${comparison.male}'),
      ex.TextCellValue('Female'),
      ex.TextCellValue('${comparison.previousFemale} -> ${comparison.female}'),
      ex.TextCellValue('Model'),
      ex.TextCellValue('${comparison.previousModel} -> ${comparison.model}'),
    ]);
  }
  blank();

  if (report.mode == EnterpriseReportMode.single) {
    final e = report.single!;
    final rows = <List<String>>[
      ['LMIS #', e.lmis],
      ['Enterprise Name', e.name],
      ['Representative', (e.data['repName'] ?? '').toString()],
      ['Phone', (e.data['phone'] ?? '').toString()],
      ['Sector', (e.data['sector'] ?? '').toString()],
      ['Sub Sector', (e.data['subSector'] ?? '').toString()],
      ['Initial Capital (ETB)', e.capital.toStringAsFixed(2)],
      [
        'Current Capital / Avg. Monthly Income (ETB)',
        e.currentCapital == null ? '' : e.currentCapital!.toStringAsFixed(2)
      ],
      ['Woreda', (e.data['woreda'] ?? '').toString()],
      ['Enterprise Location', e.location],
      ['Owning Department', e.department],
      ['Support Year', e.supportYear],
      ['Progression Status', e.progression],
      ['Model Enterprise', e.isModel ? 'Yes' : 'No'],
      ['Support Provided', e.supportProvided.join(', ')],
      ['Last Follow-Up', e.followUpLabel],
      ['Follow-Up Remarks', e.followUpRemarks],
      ['Male (ወ)', '${e.male}'],
      ['Female (ሴ)', '${e.female}'],
      ['Total (ድ)', '${e.total}'],
      ['Registered', e.registeredLabel],
      ['Last Updated', e.updatedLabel],
    ];
    for (final row in rows) {
      sheet.appendRow([
        ex.TextCellValue(row[0]),
        ex.TextCellValue(row[1]),
      ]);
    }
    if (e.auditHistory.isNotEmpty) {
      blank();
      sheet.appendRow([ex.TextCellValue('Status Update History')]);
      sheet.appendRow([
        ex.TextCellValue('Field'),
        ex.TextCellValue('From'),
        ex.TextCellValue('To'),
        ex.TextCellValue('Updated By'),
        ex.TextCellValue('When'),
      ]);
      for (final entry in e.auditHistory.reversed.take(10)) {
        sheet.appendRow([
          ex.TextCellValue((entry['field'] ?? '').toString()),
          ex.TextCellValue((entry['from'] ?? '').toString()),
          ex.TextCellValue((entry['to'] ?? '').toString()),
          ex.TextCellValue((entry['by'] ?? '').toString()),
          ex.TextCellValue(gicFormatDate(entry['at'])),
        ]);
      }
    }
  } else {
    sheet.appendRow([
      ex.TextCellValue('Total Enterprises'),
      ex.TextCellValue('Total Initial Capital (ETB)'),
      ex.TextCellValue('Total Current Capital (ETB)'),
      ex.TextCellValue('Male'),
      ex.TextCellValue('Female'),
      ex.TextCellValue('Total Operators'),
    ]);
    sheet.appendRow([
      ex.IntCellValue(report.rows.length),
      ex.DoubleCellValue(double.parse(report.totalCapital.toStringAsFixed(2))),
      ex.DoubleCellValue(
          double.parse(report.totalCurrentCapital.toStringAsFixed(2))),
      ex.IntCellValue(report.totalMale),
      ex.IntCellValue(report.totalFemale),
      ex.IntCellValue(report.totalOperators),
    ]);
    blank();
    if (report.mode == EnterpriseReportMode.expert) {
      sheet.appendRow([ex.TextCellValue('Expert'), ex.TextCellValue(report.expertLabel ?? 'All Experts')]);
      blank();
    }
    sheet.appendRow([
      ex.TextCellValue('#'),
      ex.TextCellValue('LMIS #'),
      ex.TextCellValue('Enterprise Name'),
      ex.TextCellValue('Sector'),
      ex.TextCellValue('Department'),
      ex.TextCellValue('Male'),
      ex.TextCellValue('Female'),
      ex.TextCellValue('Total'),
      ex.TextCellValue('Progression Status'),
      ex.TextCellValue('Support Year'),
      ex.TextCellValue('Representative'),
      ex.TextCellValue('Phone'),
      ex.TextCellValue('Woreda'),
      ex.TextCellValue('Location'),
      ex.TextCellValue('Current Capital'),
      ex.TextCellValue('Support Provided'),
      ex.TextCellValue('Last Follow-Up'),
    ]);
    for (var i = 0; i < report.rows.length; i++) {
      final e = report.rows[i];
      sheet.appendRow([
        ex.IntCellValue(i + 1),
        ex.TextCellValue(e.lmis),
        ex.TextCellValue(e.name),
        ex.TextCellValue((e.data['sector'] ?? '').toString()),
        ex.TextCellValue(e.department),
        ex.IntCellValue(e.male),
        ex.IntCellValue(e.female),
        ex.IntCellValue(e.total),
        ex.TextCellValue(e.progression),
        ex.TextCellValue(e.supportYear),
        ex.TextCellValue((e.data['repName'] ?? '').toString()),
        ex.TextCellValue((e.data['phone'] ?? '').toString()),
        ex.TextCellValue((e.data['woreda'] ?? '').toString()),
        ex.TextCellValue(e.location),
        ex.TextCellValue(e.currentCapital?.toStringAsFixed(2) ?? ''),
        ex.TextCellValue(e.supportProvided.join(', ')),
        ex.TextCellValue(e.followUpLabel),
      ]);
    }
  }

  if (report.rows.isEmpty && report.mode != EnterpriseReportMode.single) {
    sheet.appendRow([
      ex.TextCellValue(
          'No enterprises matched the selected period and filters.')
    ]);
  }

  final bytes = excel.save();
  if (bytes != null) {
    final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
    await FileSaver.instance.saveFile(
      name: 'GIC_Report_$stamp',
      bytes: Uint8List.fromList(bytes),
      ext: 'xlsx',
      mimeType: MimeType.microsoftExcel,
    );
  }
}

// ---------------------------------------------------------------------------
// PDF / print
// ---------------------------------------------------------------------------

pw.Widget _pdfHeader(EnterpriseReport report) {
  return pw.Container(
    padding: const pw.EdgeInsets.only(bottom: 10),
    decoration: pw.BoxDecoration(
      border:
          pw.Border(bottom: pw.BorderSide(color: PdfColors.indigo800, width: 1.4)),
    ),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text('Gofa Industrial College',
            style: pw.TextStyle(
                fontSize: 15,
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.indigo900)),
        pw.Text(report.title,
            style: pw.TextStyle(
                fontSize: 11,
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.indigo700)),
        pw.SizedBox(height: 3),
        pw.Text(
          'Period: ${report.periodLabel}  |  Department: ${report.departmentLabel}  |  Support Year: ${report.supportYearLabel}'
          '${report.expertLabel != null ? '  |  Expert: ${report.expertLabel}' : ''}',
          style: pw.TextStyle(fontSize: 8.5, color: PdfColors.grey700),
        ),
        pw.Text(
          'Filters: ${report.filterSummary}',
          style: pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
        ),
        pw.Text(
          'Prepared by: ${report.preparedByName} (${report.preparedByRole}) · '
          '${report.preparedByDepartment} · Generated: ${DateFormat('dd MMM yyyy HH:mm').format(report.generatedAt)}',
          style: pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
        ),
      ],
    ),
  );
}

pw.Widget _pdfTable(List<List<String>> data, {List<double>? widths}) {
  return pw.Table(
    border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.4),
    columnWidths: widths != null
        ? {
            for (int i = 0; i < widths.length; i++)
              i: pw.FixedColumnWidth(widths[i]),
          }
        : null,
    children: [
      for (int r = 0; r < data.length; r++)
        pw.TableRow(
          decoration: r == 0
              ? const pw.BoxDecoration(color: PdfColors.grey200)
              : null,
          children: [
            for (final cell in data[r])
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                child: pw.Text(cell,
                    style: pw.TextStyle(
                        fontSize: 7.5,
                        fontWeight: r == 0
                            ? pw.FontWeight.bold
                            : pw.FontWeight.normal)),
              ),
          ],
        ),
    ],
  );
}

pw.Widget _pdfKpis(EnterpriseReport report) {
  pw.Widget item(String label, String value) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      margin: const pw.EdgeInsets.only(right: 6, bottom: 6),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfColors.grey400, width: 0.5),
        borderRadius: pw.BorderRadius.circular(3),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(label,
              style: pw.TextStyle(fontSize: 7, color: PdfColors.grey700)),
          pw.Text(value,
              style: pw.TextStyle(
                  fontSize: 10, fontWeight: pw.FontWeight.bold)),
        ],
      ),
    );
  }

  return pw.Wrap(
    spacing: 6,
    runSpacing: 6,
    children: [
      item('Enterprises', '${report.rows.length}'),
      item('Initial Capital', 'ETB ${report.totalCapital.round()}'),
      item('Current Capital', 'ETB ${report.totalCurrentCapital.round()}'),
      item('Male', '${report.totalMale}'),
      item('Female', '${report.totalFemale}'),
      item('Total Operators', '${report.totalOperators}'),
    ],
  );
}

Future<void> printEnterpriseReportPdf(EnterpriseReport report) async {
  final doc = pw.Document(title: report.title);
  final breakdown = [
    for (final status in gicProgressionStatuses)
      '${progressionEnglish(status)}: ${report.rows.where((r) => r.progression == status).length}',
  ].join('   ·   ');

  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4.landscape,
      margin: const pw.EdgeInsets.all(28),
      header: (context) => _pdfHeader(report),
      footer: (context) => pw.Align(
        alignment: pw.Alignment.centerRight,
        child: pw.Text(
          'Generated by GIC EFOMIS · Page ${context.pageNumber} of ${context.pagesCount}',
          style: pw.TextStyle(fontSize: 7.5, color: PdfColors.grey600),
        ),
      ),
      build: (context) => [
        pw.SizedBox(height: 8),
        if (report.mode == EnterpriseReportMode.single) ...[
          _pdfTable([
            ['Field', 'Value'],
            ['LMIS #', report.single!.lmis],
            ['Enterprise Name', report.single!.name],
            ['Representative', (report.single!.data['repName'] ?? '—').toString()],
            ['Phone', (report.single!.data['phone'] ?? '—').toString()],
            ['Sector', (report.single!.data['sector'] ?? '—').toString()],
            ['Sub Sector', (report.single!.data['subSector'] ?? '—').toString()],
            ['Initial Capital (ETB)', report.single!.capital.toStringAsFixed(2)],
            [
              'Current Capital / Avg. Monthly Income (ETB)',
              report.single!.currentCapital?.toStringAsFixed(2) ?? '—'
            ],
            ['Woreda', (report.single!.data['woreda'] ?? '—').toString()],
            ['Enterprise Location', report.single!.location],
            ['Owning Department',
                report.single!.department.isEmpty ? '—' : report.single!.department],
            ['Support Year', report.single!.supportYear],
            ['Progression Status', progressionEnglish(report.single!.progression)],
            ['Model Enterprise', report.single!.isModel ? 'Yes' : 'No'],
            [
              'Support Provided',
              report.single!.supportProvided.isEmpty
                  ? '—'
                  : report.single!.supportProvided.join(', ')
            ],
            ['Last Follow-Up', report.single!.followUpLabel],
            [
              'Follow-Up Remarks',
              report.single!.followUpRemarks.isEmpty
                  ? '—'
                  : report.single!.followUpRemarks
            ],
            ['Male', '${report.single!.male}'],
            ['Female', '${report.single!.female}'],
            ['Total Operators', '${report.single!.total}'],
            ['Registered', report.single!.registeredLabel],
            ['Last Updated', report.single!.updatedLabel],
          ], widths: [170, 400]),
          if (report.single!.auditHistory.isNotEmpty) ...[
            pw.SizedBox(height: 10),
            pw.Text('Recent Status Update History',
                style: pw.TextStyle(
                    fontSize: 9, fontWeight: pw.FontWeight.bold)),
            pw.SizedBox(height: 4),
            _pdfTable([
              ['Field', 'From', 'To', 'Updated By', 'When'],
              for (final entry
                  in report.single!.auditHistory.reversed.take(8))
                [
                  (entry['field'] ?? '').toString(),
                  (entry['from'] ?? '—').toString(),
                  (entry['to'] ?? '—').toString(),
                  (entry['by'] ?? '—').toString(),
                  gicFormatDate(entry['at']),
                ],
            ], widths: [110, 130, 150, 130, 80]),
          ],
        ] else if (report.rows.isEmpty) ...[
          pw.SizedBox(height: 12),
          pw.Text('No enterprises matched the selected period and filters.',
              style: pw.TextStyle(
                  fontSize: 10, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 4),
          pw.Text('Please adjust the dates or filters and generate the report again.',
              style: const pw.TextStyle(fontSize: 9)),
        ] else ...[
          _pdfKpis(report),
          pw.SizedBox(height: 6),
          pw.Text('Progression: $breakdown',
              style: const pw.TextStyle(fontSize: 8)),
          if (report.yearComparison != null) ...[
            pw.SizedBox(height: 4),
            pw.Text(
              'Year-over-Year (${report.yearComparison!.previousYear} -> '
              '${report.yearComparison!.activeYear}): enterprises '
              '${report.yearComparison!.previousEnterprises} -> ${report.yearComparison!.enterprises}, '
              'male ${report.yearComparison!.previousMale} -> ${report.yearComparison!.male}, '
              'female ${report.yearComparison!.previousFemale} -> ${report.yearComparison!.female}, '
              'model ${report.yearComparison!.previousModel} -> ${report.yearComparison!.model}',
              style: const pw.TextStyle(fontSize: 8),
            ),
          ],
          if (report.expertLabel != null) ...[
            pw.SizedBox(height: 4),
            pw.Text(
                'Expert: ${report.expertLabel}  ·  Covered enterprises: ${report.rows.length}',
                style: pw.TextStyle(
                    fontSize: 8.5, fontWeight: pw.FontWeight.bold)),
          ],
          pw.SizedBox(height: 8),
          _pdfTable([
            ['#', 'LMIS #', 'Enterprise', 'Sector', 'Department', 'M', 'F', 'T', 'Progression', 'Year'],
            for (var i = 0; i < report.rows.length; i++)
              [
                '${i + 1}',
                report.rows[i].lmis,
                report.rows[i].name,
                (report.rows[i].data['sector'] ?? '—').toString(),
                report.rows[i].department,
                '${report.rows[i].male}',
                '${report.rows[i].female}',
                '${report.rows[i].total}',
                progressionEnglish(report.rows[i].progression),
                report.rows[i].supportYear,
              ],
          ], widths: [22, 52, 170, 100, 85, 25, 25, 25, 85, 45]),
        ],
      ],
    ),
  );

  await Printing.layoutPdf(
    name: 'GIC_${report.title.replaceAll(' ', '_')}',
    onLayout: (format) async => doc.save(),
  );
}
