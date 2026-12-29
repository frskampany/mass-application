import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../../core/utils/date_utils.dart';
import '../../../core/widgets/responsive_scaffold.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../register/presentation/register_providers.dart';
import '../../register/domain/mass_entry.dart';
import '../../../core/l10n/app_strings.dart';

class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});
  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  bool _exporting = false;
  bool _traditionalFormat = true;

  Future<void> _export(
    String year,
    List<MassEntry> entries,
    String? month,
  ) async {
    setState(() => _exporting = true);
    try {
      final profile = ref.read(userProfileProvider).asData?.value;
      final rows =
          entries.where((e) => month == null || e.month == month).toList()
            ..sort((a, b) {
              final byReceivedDate = a.date.compareTo(b.date);
              if (byReceivedDate != 0) return byReceivedDate;
              return (a.createdAt ?? DateTime(1970)).compareTo(
                b.createdAt ?? DateTime(1970),
              );
            });
      final doc = pw.Document();
      final title = month == null
          ? 'Yearly Mass Register · $year'
          : '$month $year Mass Register';
      doc.addPage(
        pw.MultiPage(
          pageFormat: _traditionalFormat
              ? PdfPageFormat.a4.landscape
              : PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(32),
          build: (_) => [
            pw.Text(
              'MASS REGISTER',
              style: pw.TextStyle(
                fontSize: 11,
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.brown,
              ),
            ),
            pw.SizedBox(height: 8),
            pw.Text(
              title,
              style: pw.TextStyle(fontSize: 22, fontWeight: pw.FontWeight.bold),
            ),
            pw.SizedBox(height: 4),
            pw.Text(
              '${profile?.parish ?? 'Parish'} · ${profile?.diocese ?? 'Diocese'}',
            ),
            pw.SizedBox(height: 18),
            pw.TableHelper.fromTextArray(
              headers: _traditionalFormat
                  ? const [
                      'No.',
                      'Received date',
                      'Mass intention',
                      'Offered by',
                      'Amount',
                      'Status',
                      'Celebrated on',
                    ]
                  : const [
                      'Received date',
                      'Mass intention',
                      'Offered by',
                      'Remark',
                      'Amount',
                      'Status',
                      'Celebrated on',
                    ],
              data: rows.asMap().entries.map((row) {
                final index = row.key;
                final entry = row.value;
                final celebratedDate = entry.celebratedOn == null
                    ? '-'
                    : AppDateUtils.formatForPdf(
                        AppDateUtils.toLocalDateString(entry.celebratedOn!),
                      );
                final status = entry.celebrated ? 'Celebrated' : 'Pending';
                return _traditionalFormat
                    ? [
                        '${index + 1}',
                        AppDateUtils.formatForPdf(entry.date),
                        AppStrings.massType(context, entry.type),
                        entry.offeredBy,
                        CurrencyFormatter.formatPdf(entry.amount),
                        status,
                        celebratedDate,
                      ]
                    : [
                        AppDateUtils.formatForPdf(entry.date),
                        AppStrings.massType(context, entry.type),
                        entry.offeredBy,
                        entry.remark,
                        CurrencyFormatter.formatPdf(entry.amount),
                        status,
                        celebratedDate,
                      ];
              }).toList(),
              headerStyle: pw.TextStyle(
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.white,
              ),
              headerDecoration: const pw.BoxDecoration(color: PdfColors.brown),
              cellStyle: const pw.TextStyle(fontSize: 8),
              cellPadding: const pw.EdgeInsets.all(4),
            ),
            pw.SizedBox(height: 14),
            pw.Text(
              'Intentions: ${rows.length}    Celebrated: ${rows.where((e) => e.celebrated).length}    Pending: ${rows.where((e) => !e.celebrated).length}    Total: ${CurrencyFormatter.formatPdf(rows.fold<double>(0, (sum, e) => sum + e.amount))}',
              style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
            ),
          ],
        ),
      );
      await Printing.layoutPdf(
        onLayout: (_) => doc.save(),
        name: 'mass-register-${month?.toLowerCase() ?? 'year'}-$year.pdf',
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not create the report. Please try again.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors =
        Theme.of(context).extension<RegisterColors>() ?? RegisterColors.light;
    final user = ref.watch(currentUserProvider);
    final profile = ref.watch(userProfileProvider).asData?.value;
    final yearsAsync = ref.watch(yearsProvider);
    final years = yearsAsync.asData?.value ?? [DateTime.now().year.toString()];
    final year = ref.watch(selectedYearProvider);
    ref.listen(yearsProvider, (_, next) {
      final availableYears = next.asData?.value;
      if (availableYears != null &&
          availableYears.isNotEmpty &&
          !availableYears.contains(ref.read(selectedYearProvider))) {
        ref.read(selectedYearProvider.notifier).state = availableYears.last;
      }
    });
    final summary = ref.watch(yearSummaryProvider);
    final entriesAsync = ref.watch(yearEntriesProvider);
    final name =
        profile?.name ??
        user?.email.split('@').first ??
        'Priest';
    return ResponsiveScaffold(
      selectedIndex: 1,
      userName: name,
      parishName: profile?.parish ?? '',
      dioceseName: profile?.diocese ?? '',
      dueCount: 0,
      onSignOut: () => ref.read(authNotifierProvider.notifier).signOut(),
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 900),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                AppStrings.text(
                                  context,
                                  'Reports',
                                  'റിപ്പോർട്ടുകൾ',
                                ),
                                style: TextStyle(
                                  fontFamily: AppTypography.fontBook,
                                  fontSize: 32,
                                  fontWeight: FontWeight.w600,
                                  color: colors.ink,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                AppStrings.text(
                                  context,
                                  'Print or share your parish register',
                                  'ഇടവക രജിസ്റ്റർ പ്രിന്റ് ചെയ്യുക അല്ലെങ്കിൽ പങ്കിടുക',
                                ),
                                style: TextStyle(color: colors.ink2),
                              ),
                            ],
                          ),
                        ),
                        DropdownButton<String>(
                          value: years.contains(year) ? year : years.first,
                          items: years
                              .map(
                                (y) =>
                                    DropdownMenuItem(value: y, child: Text(y)),
                              )
                              .toList(),
                          onChanged: (v) {
                            if (v != null) {
                              ref.read(selectedYearProvider.notifier).state = v;
                            }
                          },
                        ),
                      ],
                    ),
                    if (entriesAsync.isLoading) ...[
                      const SizedBox(height: 12),
                      const LinearProgressIndicator(),
                    ],
                    if (entriesAsync.hasError)
                      TextButton.icon(
                        onPressed: () => ref.invalidate(yearEntriesProvider),
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text(
                          'Could not load report data. Tap to retry.',
                        ),
                      ),
                    if (yearsAsync.hasError)
                      TextButton.icon(
                        onPressed: () => ref.invalidate(yearsProvider),
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text(
                          'Could not load report years. Tap to retry.',
                        ),
                      ),
                    if (entriesAsync.hasValue && entriesAsync.value!.isEmpty)
                      const Padding(
                        padding: EdgeInsets.only(top: 12),
                        child: Text('No entries recorded for this year yet.'),
                      ),
                    const SizedBox(height: 20),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final items = [
                          (
                            'Received',
                            '${summary.received}',
                            Icons.inbox_outlined,
                          ),
                          (
                            'Celebrated',
                            '${summary.celebrated}',
                            Icons.check_circle_outline,
                          ),
                          (
                            'Pending',
                            '${summary.pending}',
                            Icons.schedule_outlined,
                          ),
                          (
                            'Total amount',
                            CurrencyFormatter.format(summary.totalAmount),
                            Icons.payments_outlined,
                          ),
                        ];
                        final cols = constraints.maxWidth > 620 ? 4 : 2;
                        return GridView.count(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          crossAxisCount: cols,
                          childAspectRatio: cols == 4 ? 1.75 : 1.7,
                          crossAxisSpacing: 10,
                          mainAxisSpacing: 10,
                          children: items
                              .map(
                                (item) => _StatCard(
                                  label: item.$1,
                                  value: item.$2,
                                  icon: item.$3,
                                ),
                              )
                              .toList(),
                        );
                      },
                    ),
                    const SizedBox(height: 28),
                    Text(
                      'Export register',
                      style: TextStyle(
                        fontFamily: AppTypography.fontBook,
                        fontSize: 21,
                        fontWeight: FontWeight.w600,
                        color: colors.ink,
                      ),
                    ),
                    const SizedBox(height: 10),
                    _ExportTile(
                      icon: Icons.calendar_month_outlined,
                      title: 'Monthly report',
                      subtitle: 'Choose a month · entries and totals',
                      onTap: entriesAsync.hasValue && !_exporting
                          ? () async {
                              final month = await showModalBottomSheet<String>(
                                context: context,
                                showDragHandle: true,
                                builder: (ctx) => SafeArea(
                                  child: ListView(
                                    shrinkWrap: true,
                                    children: AppConstants.months
                                        .map(
                                          (m) => ListTile(
                                            title: Text(m),
                                            onTap: () => Navigator.pop(ctx, m),
                                          ),
                                        )
                                        .toList(),
                                  ),
                                ),
                              );
                              if (month != null && context.mounted) {
                                await _export(year, entriesAsync.value!, month);
                              }
                            }
                          : null,
                    ),
                    SwitchListTile(
                      title: const Text('Traditional Register Book Format'),
                      subtitle: const Text(
                        'Turn off for Monthly Summary Report',
                      ),
                      value: _traditionalFormat,
                      onChanged: (v) => setState(() => _traditionalFormat = v),
                    ),
                    const SizedBox(height: 10),
                    _ExportTile(
                      icon: Icons.description_outlined,
                      title: 'Yearly report',
                      subtitle: 'All twelve months with totals',
                      onTap: entriesAsync.hasValue && !_exporting
                          ? () => _export(year, entriesAsync.value!, null)
                          : null,
                    ),
                    if (_exporting)
                      const Padding(
                        padding: EdgeInsets.only(top: 16),
                        child: LinearProgressIndicator(),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  final String label, value;
  final IconData icon;
  const _StatCard({
    required this.label,
    required this.value,
    required this.icon,
  });
  @override
  Widget build(BuildContext context) {
    final c =
        Theme.of(context).extension<RegisterColors>() ?? RegisterColors.light;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 20, color: c.wine),
            const SizedBox(height: 8),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: AppTypography.fontBook,
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: c.ink,
              ),
            ),
            Text(label, style: TextStyle(fontSize: 12, color: c.ink2)),
          ],
        ),
      ),
    );
  }
}

class _ExportTile extends StatelessWidget {
  final IconData icon;
  final String title, subtitle;
  final VoidCallback? onTap;
  const _ExportTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });
  @override
  Widget build(BuildContext context) {
    final c =
        Theme.of(context).extension<RegisterColors>() ?? RegisterColors.light;
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: c.sheet2,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: c.wine),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: TextStyle(fontSize: 13, color: c.ink2),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: c.ink2),
            ],
          ),
        ),
      ),
    );
  }
}
