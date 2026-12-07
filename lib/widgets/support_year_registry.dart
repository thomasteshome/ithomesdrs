import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import 'app_ui.dart';

/// ============================================================================
/// SUPPORT-YEAR ENTERPRISE REGISTRY HELPERS
/// ----------------------------------------------------------------------------
/// Shared by the Dean Portal and Department Head Dashboard so both registries
/// group enterprises by the Ethiopian (ዓ.ም) year they started receiving
/// support, with Excel-style sheet tabs and a dynamic Amharic report banner.
/// ============================================================================

/// Sentinel tab that shows enterprises from every support year.
const String allSupportYears = 'All Years';

/// Progression statuses (ቆይታ) — how the enterprise is progressing now.
const List<String> gicProgressionStatuses = [
  'አዲስ (New)',
  'ነባር (Existing/Active)',
  'በማደግ ላይ (Growing)',
  'ሞዴል (Model Enterprise)',
  'የተመረቀ (Graduated)',
];

const String gicModelProgression = 'ሞዴል (Model Enterprise)';
const String gicActiveProgression = 'ነባር (Existing/Active)';

/// Concrete college / expert assistance an enterprise has received.
const List<String> gicSupportProvidedOptions = [
  'Technical Training',
  'Business/Financial Coaching',
  'Workspace/Equipment',
  'Market Linkage',
  'Formalization/Licensing',
];

const TextStyle gicAmharicStyle = TextStyle(
  fontFamilyFallback: ['Noto Sans Ethiopic', 'Abyssinica SIL'],
);

/// The currently active Ethiopian (ዓ.ም) year. The Ethiopian new year falls on
/// 11 September, so months before September still belong to the previous year.
int gicCurrentSupportYear() {
  final now = DateTime.now();
  return now.month >= 9 ? now.year - 7 : now.year - 8;
}

/// Ethiopian support year (ዓ.ም) for a Gregorian date. Matches
/// [gicCurrentSupportYear]: the Ethiopian new year starts 11 September.
int gicSupportYearForDate(DateTime date) =>
    date.month >= 9 ? date.year - 7 : date.year - 8;

/// Normalize a stored `supportYear` value (may be int or string).
String gicNormalizeYear(dynamic raw) =>
    raw == null ? '' : raw.toString().trim();

/// The Ethiopian year a report belongs to: its recorded `supportYear` when
/// present, otherwise derived from its submission / completion date so field
/// reports line up with the Enterprise Registry years.
String gicReportSupportYear(Map<String, dynamic> data) {
  final recorded = gicNormalizeYear(data['supportYear']);
  if (recorded.isNotEmpty) return recorded;
  for (final key in const [
    'reportDate',
    'completedAt',
    'timestamp',
    'updatedAt',
    'createdAt',
    'endDate',
    'startDate',
  ]) {
    final raw = data[key];
    DateTime? dt;
    if (raw is Timestamp) {
      dt = raw.toDate();
    } else if (raw is DateTime) {
      dt = raw;
    } else if (raw != null) {
      dt = DateTime.tryParse(raw.toString());
    }
    if (dt != null) return gicSupportYearForDate(dt).toString();
  }
  return '';
}

/// Support tags persisted on the record (list or legacy comma string).
List<String> gicSupportTags(Map<String, dynamic> data) {
  final raw = data['supportProvided'];
  if (raw is List) {
    return raw
        .map((e) => e.toString().trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }
  if (raw is String) {
    return raw
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }
  return const [];
}

/// Latest follow-up / inspection date stored on the record.
DateTime? gicFollowUpDate(Map<String, dynamic> data) {
  final raw = data['lastFollowUp'] ?? data['lastFollowUpDate'];
  if (raw is Timestamp) return raw.toDate();
  if (raw is DateTime) return raw;
  if (raw != null) return DateTime.tryParse(raw.toString());
  return null;
}

String gicFormatDate(dynamic raw) {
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

/// Audit trail entries (who changed progression / model status, and when).
List<Map<String, dynamic>> gicAuditHistory(Map<String, dynamic> data) {
  final raw = data['auditHistory'];
  if (raw is! List) return const [];
  return raw
      .whereType<Map>()
      .map((e) => Map<String, dynamic>.from(e))
      .toList();
}

/// Progression badge + the support tags that back the current standing.
Widget gicProgressionCell(Map<String, dynamic> data) {
  final tags = gicSupportTags(data);
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      gicProgressionBadge(gicProgressionOf(data)),
      if (tags.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [for (final tag in tags) gicSupportTag(tag)],
          ),
        ),
    ],
  );
}

Widget gicSupportTag(String label) {
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: const Color(0xFFF1F5F9),
      borderRadius: BorderRadius.circular(5),
      border: Border.all(color: const Color(0xFFE2E8F0)),
    ),
    child: Text(label,
        style: const TextStyle(
            fontSize: 10, fontWeight: FontWeight.w600, color: Color(0xFF475569))),
  );
}

/// Initial vs. current capital snapshot (growth against the initial capital).
Widget gicCapitalCell(Map<String, dynamic> data) {
  final String initial = formatInitialCapital(data['initialCapital']);
  final rawCurrent = data['currentCapital'];
  final num? current = rawCurrent is num
      ? rawCurrent
      : num.tryParse(rawCurrent?.toString().trim() ?? '');
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text('Init: $initial',
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
      Text(current == null ? 'Cur: —' : 'Cur: ${formatInitialCapital(current)}',
          style: TextStyle(
              fontSize: 11.5,
              color: current == null
                  ? const Color(0xFF94A3B8)
                  : const Color(0xFF0F766E))),
    ],
  );
}

/// Safe read of an enterprise's progression status.
String gicProgressionOf(Map<String, dynamic> data) {
  final raw = (data['progressionStatus'] ?? '').toString().trim();
  return raw.isEmpty ? gicActiveProgression : raw;
}

/// Legend / badge color for a progression status.
Color gicProgressionColor(String status) {
  if (status.startsWith('አዲስ')) return const Color(0xFF2563EB);
  if (status.startsWith('በማደግ')) return const Color(0xFF16A34A);
  if (status.startsWith('ሞዴል')) return const Color(0xFFD97706);
  if (status.startsWith('የተመረቀ')) return const Color(0xFF7C3AED);
  return const Color(0xFF0D9488);
}

/// Small colored pill that shows how an enterprise is progressing now.
Widget gicProgressionBadge(String status) {
  final color = gicProgressionColor(status);
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.10),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: color.withValues(alpha: 0.45)),
    ),
    child: Text(
      status,
      style: gicAmharicStyle.copyWith(
        color: color,
        fontSize: 11.5,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

/// The dynamic report banner shown above the enterprise table. The year line
/// follows the active bottom year tab.
class SupportYearReportBanner extends StatelessWidget {
  final String selectedYear;

  const SupportYearReportBanner({super.key, required this.selectedYear});

  @override
  Widget build(BuildContext context) {
    final bool allYears = selectedYear == allSupportYears;
    final String yearLine = allYears
        ? 'በሁሉም ዓመታት በንግድ እና አገልግሎት የተደራጁ ኢንተርፕራይዞች መረጃ'
        : 'በ$selectedYear ዓ.ም በንግድ እና አገልግሎት የተደራጁ ኢንተርፕራይዞች መረጃ';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            const Color(0xFF0D47A1).withValues(alpha: 0.06),
            const Color(0xFF0D9488).withValues(alpha: 0.06),
          ],
        ),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF0D47A1).withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            'ጎፋ ኢንዱስትሪያል ኮሌጅ',
            textAlign: TextAlign.center,
            style: gicAmharicStyle.copyWith(
              fontSize: 19,
              fontWeight: FontWeight.w800,
              color: const Color(0xFF0D47A1),
            ),
          ),
          const SizedBox(height: 3),
          Text(
            'ብፕሮግራም ድጋፍ የሚደረግላቸው ነባር ንግድና አገልግሎት ነባር ኢንተርፕራይዞች',
            textAlign: TextAlign.center,
            style: gicAmharicStyle.copyWith(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: const Color(0xFF334155),
            ),
          ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFF0D9488).withValues(alpha: 0.35)),
            ),
            child: Text(
              yearLine,
              textAlign: TextAlign.center,
              style: gicAmharicStyle.copyWith(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: const Color(0xFF0F766E),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Tap-friendly action button used inside the compact mobile registry card.
class EnterpriseMobileAction extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final Color color;
  final VoidCallback? onPressed;

  const EnterpriseMobileAction(
      {super.key,
      required this.icon,
      required this.tooltip,
      required this.color,
      this.onPressed});

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onPressed,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Icon(icon,
                size: 20,
                color: onPressed == null ? Colors.grey.shade300 : color),
          ),
        ),
      ),
    );
  }
}

/// Compact enterprise card used instead of the wide DataTable on phones so
/// every field stays readable at 14–16px without horizontal shrinking.
class EnterpriseMobileCard extends StatelessWidget {
  final int index;
  final Map<String, dynamic> data;
  final List<Widget> actions;
  final VoidCallback onToggleModel;

  const EnterpriseMobileCard({
    super.key,
    required this.index,
    required this.data,
    required this.actions,
    required this.onToggleModel,
  });

  @override
  Widget build(BuildContext context) {
    final bool isModel = data['isModel'] == true;
    final int male = (data['maleCount'] as num?)?.toInt() ?? 0;
    final int female = (data['femaleCount'] as num?)?.toInt() ?? 0;
    final String year = gicNormalizeYear(data['supportYear']);
    final String lat = (data['lat'] ?? '').toString();
    final String lng = (data['lng'] ?? '').toString();
    final tags = gicSupportTags(data);
    final followUp = gicFollowUpDate(data);
    final rawCurrent = data['currentCapital'];
    final num? current = rawCurrent is num
        ? rawCurrent
        : num.tryParse(rawCurrent?.toString().trim() ?? '');

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  '${index + 1}. ${(data['entName'] ?? 'Unnamed enterprise').toString()}',
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w700),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: isModel ? 'Remove model status' : 'Mark as model',
                icon: Icon(isModel ? Icons.star : Icons.star_border,
                    color: Colors.amber, size: 24),
                onPressed: onToggleModel,
              ),
            ],
          ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              if ((data['lmis'] ?? '').toString().isNotEmpty)
                _tag('LMIS ${data['lmis']}'),
              if ((data['sector'] ?? '').toString().isNotEmpty)
                _tag((data['sector'] ?? '').toString()),
              if (year.isNotEmpty) _tag('$year ዓ.ም'),
            ],
          ),
          const SizedBox(height: 8),
          gicProgressionBadge(gicProgressionOf(data)),
          if (tags.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [for (final tag in tags) gicSupportTag(tag)],
            ),
          ],
          const SizedBox(height: 8),
          _line(Icons.account_tree_outlined,
              (data['department'] ?? 'No department').toString()),
          _line(Icons.person_outline,
              (data['repName'] ?? 'No representative').toString()),
          _line(Icons.phone_outlined, (data['phone'] ?? 'No phone').toString()),
          _line(Icons.place_outlined,
              '${(data['woreda'] ?? '—').toString()}${lat.isEmpty && lng.isEmpty ? '' : ' · $lat, $lng'}'),
          _line(Icons.groups_outlined, 'ወ $male · ሴ $female · ድ ${male + female}'),
          _line(
              Icons.payments_outlined,
              'Initial ${formatInitialCapital(data['initialCapital'])}'
                  '${current == null ? '' : ' · Current ${formatInitialCapital(current)}'}'),
          if (followUp != null)
            _line(Icons.event_available_outlined,
                'Last follow-up: ${gicFormatDate(followUp)}'),
          const Divider(height: 18),
          Wrap(spacing: 6, runSpacing: 6, children: actions),
        ],
      ),
    );
  }

  Widget _line(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 14, color: const Color(0xFF64748B)),
          const SizedBox(width: 6),
          Expanded(
            child: Text(text,
                style: const TextStyle(
                    fontSize: 13.5, color: Color(0xFF334155), height: 1.35)),
          ),
        ],
      ),
    );
  }

  Widget _tag(String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: const Color(0xFFF1F5F9),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Text(label,
          style: const TextStyle(
              fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFF475569))),
    );
  }
}

// ---------------------------------------------------------------------------
// Support-year validation & persistence
// ---------------------------------------------------------------------------

final RegExp _supportYearPattern = RegExp(r'^\d{4}$');

/// A support-year tab label must be exactly four digits.
bool isValidSupportYear(String value) =>
    _supportYearPattern.hasMatch(value.trim());

/// Validation shared by the Add and Edit Year dialogs: four digits and no
/// duplicate tab. The year being edited is passed as [ignoreYear] so it does
/// not collide with itself.
String? validateSupportYear(
  String? raw, {
  Iterable<String> existingYears = const [],
  String? ignoreYear,
}) {
  final value = (raw ?? '').trim();
  if (value.isEmpty) return 'Enter a support year';
  if (!isValidSupportYear(value)) {
    return 'Enter a valid 4-digit year (e.g. 2019)';
  }
  for (final year in existingYears) {
    if (year == value && year != ignoreYear) {
      return '$value already has a year tab';
    }
  }
  return null;
}

/// Years added via "+" plus years hidden from the tab bar. Persisted in
/// `settings/support_years` so edits/deletes survive a reload and stay in sync
/// between the Dean and Department Head registries. The reports screen keeps
/// its own document ([docId]) because its year tabs come from report dates.
class SupportYearConfig {
  final Set<String> customYears;
  final Set<String> deletedYears;

  SupportYearConfig({Set<String>? customYears, Set<String>? deletedYears})
      : customYears = customYears ?? <String>{},
        deletedYears = deletedYears ?? <String>{};

  /// Default settings document shared by the enterprise registries.
  static const String registryDocument = 'support_years';

  /// Settings document used by the Field Support Reports year tabs.
  static const String reportsDocument = 'report_support_years';

  static Future<SupportYearConfig> load(
      {String docId = registryDocument}) async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection('settings')
          .doc(docId)
          .get();
      final data = doc.data() ?? const <String, dynamic>{};
      return SupportYearConfig(
        customYears: _stringSet(data['customYears']),
        deletedYears: _stringSet(data['deletedYears']),
      );
    } catch (_) {
      return SupportYearConfig();
    }
  }

  Future<void> save({String docId = registryDocument}) async {
    try {
      await FirebaseFirestore.instance
          .collection('settings')
          .doc(docId)
          .set({
        'customYears': customYears.toList()..sort(),
        'deletedYears': deletedYears.toList()..sort(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (_) {
      // The tab bar still works from local state when the write fails.
    }
  }

  static Set<String> _stringSet(dynamic raw) {
    if (raw is! List) return <String>{};
    return raw
        .map((e) => gicNormalizeYear(e))
        .where((e) => e.isNotEmpty)
        .toSet();
  }
}

/// Retag every enterprise whose `supportYear` is [oldYear] so a renamed year
/// keeps its associated records.
Future<void> renameSupportYearRecords(String oldYear, String newYear) async {
  final collection = FirebaseFirestore.instance.collection('enterprises');
  final queries = <Query>[
    collection.where('supportYear', isEqualTo: oldYear),
  ];
  final int? numeric = int.tryParse(oldYear);
  if (numeric != null) {
    // Legacy records may store the year as a number.
    queries.add(collection.where('supportYear', isEqualTo: numeric));
  }
  for (final query in queries) {
    try {
      final docs = (await query.get()).docs;
      for (var i = 0; i < docs.length; i += 400) {
        final batch = FirebaseFirestore.instance.batch();
        for (final doc in docs.skip(i).take(400)) {
          batch.update(doc.reference, {
            'supportYear': newYear,
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
        await batch.commit();
      }
    } catch (_) {
      // Rename the tab even when records cannot be retagged (e.g. offline).
    }
  }
}

/// Retag completed reports (expert plans) so they follow a renamed year. The
/// report's year may be recorded directly or derived from its submission date,
/// so every completed report is matched with the shared year helper.
Future<void> renameSupportReportYears(String oldYear, String newYear) async {
  try {
    final docs = (await FirebaseFirestore.instance
            .collection('expert_plans')
            .where('status', isEqualTo: 'Completed')
            .get())
        .docs;
    final matching = docs
        .where((doc) => gicReportSupportYear(doc.data()) == oldYear)
        .toList();
    for (var i = 0; i < matching.length; i += 400) {
      final batch = FirebaseFirestore.instance.batch();
      for (final doc in matching.skip(i).take(400)) {
        batch.update(doc.reference, {
          'supportYear': newYear,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
      await batch.commit();
    }
  } catch (_) {
    // The tab is still renamed even when reports cannot be retagged.
  }
}

/// Prompt for a new Ethiopian support year, returned as a trimmed string.
Future<String?> showAddSupportYearDialog(
  BuildContext context, {
  List<String> existingYears = const [],
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _SupportYearDialog(
      title: 'Add Support Year',
      confirmLabel: 'Add Year',
      existingYears: existingYears,
    ),
  );
}

/// Prompt to rename an existing support year, pre-filled with its value.
Future<String?> showEditSupportYearDialog(
  BuildContext context, {
  required String currentYear,
  List<String> existingYears = const [],
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _SupportYearDialog(
      title: 'Edit Support Year',
      confirmLabel: 'Save Year',
      initialYear: currentYear,
      existingYears: existingYears,
      ignoreYear: currentYear,
    ),
  );
}

/// Brief confirmation before a year tab is removed.
Future<bool> showDeleteSupportYearDialog(
  BuildContext context, {
  required String year,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: const Text('Delete Support Year'),
      content: Text(
        'Remove "$year" from the year tabs?\n\n'
        'Enterprise records tagged with $year are kept and still appear under '
        '"$allSupportYears".',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Cancel', style: TextStyle(color: Colors.blueGrey)),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFFDC2626),
            foregroundColor: Colors.white,
          ),
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('Delete Year'),
        ),
      ],
    ),
  );
  return result ?? false;
}

/// Shared Add / Edit year form with immediate 4-digit + duplicate validation.
class _SupportYearDialog extends StatefulWidget {
  final String title;
  final String confirmLabel;
  final String? initialYear;
  final List<String> existingYears;
  final String? ignoreYear;

  const _SupportYearDialog({
    required this.title,
    required this.confirmLabel,
    this.initialYear,
    this.existingYears = const [],
    this.ignoreYear,
  });

  @override
  State<_SupportYearDialog> createState() => _SupportYearDialogState();
}

class _SupportYearDialogState extends State<_SupportYearDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialYear ?? '');

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    Navigator.pop(context, _controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: Text(widget.title),
      content: Form(
        key: _formKey,
        autovalidateMode: AutovalidateMode.onUserInteraction,
        child: TextFormField(
          controller: _controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          maxLength: 4,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          style: gicAmharicStyle,
          decoration: const InputDecoration(
            labelText: 'Support Year (ዓ.ም)',
            hintText: 'e.g. 2019',
            prefixIcon: Icon(Icons.calendar_month_rounded, size: 20),
            counterText: '',
          ),
          validator: (value) => validateSupportYear(
            value,
            existingYears: widget.existingYears,
            ignoreYear: widget.ignoreYear,
          ),
          onFieldSubmitted: (_) => _submit(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel', style: TextStyle(color: Colors.blueGrey)),
        ),
        ElevatedButton(onPressed: _submit, child: Text(widget.confirmLabel)),
      ],
    );
  }
}

/// Excel sheet-style year tab bar docked at the bottom of the registry card.
class SupportYearTabBar extends StatelessWidget {
  final List<String> years;
  final String selectedYear;
  final ValueChanged<String> onYearSelected;

  /// When null the "+" add-year tab is hidden (e.g. reports, whose years are
  /// derived from submitted report dates).
  final VoidCallback? onAddYear;

  /// Optional per-year management actions. When provided, every year tab
  /// except [allSupportYears] gets an edit / delete menu (All Years is locked).
  final ValueChanged<String>? onYearEdit;
  final ValueChanged<String>? onYearDelete;

  /// When false the "N Years" indicator is hidden so a screen can show the
  /// count in its own footer instead.
  final bool showYearCount;

  const SupportYearTabBar({
    super.key,
    required this.years,
    required this.selectedYear,
    required this.onYearSelected,
    this.onAddYear,
    this.onYearEdit,
    this.onYearDelete,
    this.showYearCount = true,
  });

  @override
  Widget build(BuildContext context) {
    final tabs = <String>[allSupportYears, ...years];
    return Container(
      height: 46,
      decoration: const BoxDecoration(
        color: Color(0xFFF1F5F9),
        border: Border(top: BorderSide(color: Color(0xFFCBD5E1))),
      ),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final year in tabs)
                    _yearTab(year, active: year == selectedYear),
                  // "+" to add a new support year sheet
                  if (onAddYear != null)
                    InkWell(
                      onTap: onAddYear,
                      child: Container(
                        width: 44,
                        height: 46,
                        alignment: Alignment.center,
                        decoration: const BoxDecoration(
                          border:
                              Border(right: BorderSide(color: Color(0xFFCBD5E1))),
                        ),
                        child: const Icon(Icons.add_rounded,
                            size: 20, color: Color(0xFF475569)),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (showYearCount)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  const Icon(Icons.grid_on_rounded,
                      size: 14, color: Color(0xFF94A3B8)),
                  const SizedBox(width: 6),
                  Text(
                    '${years.length} ${years.length == 1 ? 'Year' : 'Years'}',
                    style: const TextStyle(
                        fontSize: 11.5,
                        color: Color(0xFF64748B),
                        fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _yearTab(String year, {required bool active}) {
    final bool locked = year == allSupportYears;
    final bool manageable =
        !locked && (onYearEdit != null || onYearDelete != null);
    final Color iconColor =
        active ? const Color(0xFF0D47A1) : const Color(0xFF64748B);

    Widget tab({Widget? trailing}) {
      return Container(
        height: 46,
        alignment: Alignment.center,
        padding: EdgeInsets.only(
          left: manageable ? 14 : 18,
          right: manageable ? 2 : 18,
        ),
        decoration: BoxDecoration(
          color: active ? Colors.white : Colors.transparent,
          border: Border(
            right: const BorderSide(color: Color(0xFFCBD5E1)),
            bottom: BorderSide(
              color: active ? const Color(0xFF0D47A1) : Colors.transparent,
              width: 3,
            ),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              year,
              style: TextStyle(
                fontSize: 13,
                fontWeight: active ? FontWeight.w800 : FontWeight.w500,
                color:
                    active ? const Color(0xFF0D47A1) : const Color(0xFF475569),
              ),
            ),
            if (trailing != null) trailing,
          ],
        ),
      );
    }

    if (!manageable) {
      return InkWell(onTap: () => onYearSelected(year), child: tab());
    }

    return InkWell(
      onTap: () => onYearSelected(year),
      child: tab(
        trailing: PopupMenuButton<String>(
          tooltip: 'Edit or delete $year',
          padding: EdgeInsets.zero,
          iconSize: 16,
          icon: Icon(Icons.expand_more_rounded, size: 18, color: iconColor),
          onSelected: (action) {
            if (action == 'edit') {
              onYearEdit?.call(year);
            } else if (action == 'delete') {
              onYearDelete?.call(year);
            }
          },
          itemBuilder: (_) => const [
            PopupMenuItem(
              value: 'edit',
              child: Row(
                children: [
                  Icon(Icons.edit_rounded, size: 18, color: Color(0xFF0D9488)),
                  SizedBox(width: 10),
                  Text('Edit year'),
                ],
              ),
            ),
            PopupMenuItem(
              value: 'delete',
              child: Row(
                children: [
                  Icon(Icons.delete_outline_rounded,
                      size: 18, color: Color(0xFFDC2626)),
                  SizedBox(width: 10),
                  Text('Delete year',
                      style: TextStyle(color: Color(0xFFDC2626))),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Compact year-over-year comparison strip shown above the registry table.
/// Compares the active Support Year against the previous year.
class SupportYearComparisonStrip extends StatelessWidget {
  final String activeYear;
  final String previousYear;
  final int enterprises;
  final int previousEnterprises;
  final int male;
  final int previousMale;
  final int female;
  final int previousFemale;
  final int total;
  final int previousTotal;
  final int model;
  final int previousModel;

  const SupportYearComparisonStrip({
    super.key,
    required this.activeYear,
    required this.previousYear,
    required this.enterprises,
    required this.previousEnterprises,
    required this.male,
    required this.previousMale,
    required this.female,
    required this.previousFemale,
    required this.total,
    required this.previousTotal,
    required this.model,
    required this.previousModel,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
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
              const Icon(Icons.compare_arrows_rounded,
                  size: 16, color: Color(0xFF0D9488)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Year-over-Year: $previousYear → $activeYear ዓ.ም',
                  style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF334155)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _metric('Enterprises', enterprises, previousEnterprises,
                  Icons.business_rounded, const Color(0xFF2563EB)),
              _metric('ወ Male', male, previousMale, Icons.male_rounded,
                  const Color(0xFF0891B2)),
              _metric('ሴ Female', female, previousFemale, Icons.female_rounded,
                  const Color(0xFFDB2777)),
              _metric('ድ Total', total, previousTotal, Icons.groups_rounded,
                  const Color(0xFF0D9488)),
              _metric('Model', model, previousModel, Icons.star_rounded,
                  const Color(0xFFD97706)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _metric(
      String label, int current, int previous, IconData icon, Color color) {
    final int delta = current - previous;
    final bool up = delta > 0;
    final bool flat = delta == 0;
    final Color deltaColor = flat
        ? const Color(0xFF64748B)
        : (up ? const Color(0xFF16A34A) : const Color(0xFFDC2626));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 5),
          Text('$label ',
              style: TextStyle(
                  fontSize: 11, fontWeight: FontWeight.w700, color: color)),
          Text('$current',
              style: const TextStyle(
                  fontSize: 12, fontWeight: FontWeight.w800)),
          const SizedBox(width: 5),
          Text(
            flat ? '±0' : '${up ? '+' : ''}$delta',
            style: TextStyle(
                fontSize: 11, fontWeight: FontWeight.w800, color: deltaColor),
          ),
        ],
      ),
    );
  }
}

/// Empty-state with quick recovery actions (switch year, clear search/filter).
class EnterpriseRegistryEmptyState extends StatelessWidget {
  final String title;
  final String? subtitle;
  final List<Widget> actions;

  const EnterpriseRegistryEmptyState({
    super.key,
    required this.title,
    this.subtitle,
    this.actions = const [],
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.inbox_outlined, size: 52, color: Colors.grey.shade400),
            const SizedBox(height: 10),
            Text(title,
                textAlign: TextAlign.center,
                style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF475569))),
            if (subtitle != null) ...[
              const SizedBox(height: 6),
              Text(subtitle!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 13,
                      color: Colors.grey.shade600,
                      height: 1.4)),
            ],
            if (actions.isNotEmpty) ...[
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: actions,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
