import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/l10n/app_strings.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/date_utils.dart';
import '../../../core/widgets/responsive_scaffold.dart';
import '../../auth/presentation/auth_providers.dart';
import '../data/register_repository.dart';
import '../domain/mass_entry.dart';
import '../domain/mass_type.dart';
import 'register_providers.dart';
import 'widgets/entry_form_modal.dart';

class CholliyathScreen extends ConsumerStatefulWidget {
  const CholliyathScreen({super.key});

  @override
  ConsumerState<CholliyathScreen> createState() => _CholliyathScreenState();
}

class _CholliyathScreenState extends ConsumerState<CholliyathScreen> {
  DateTime date = DateTime.now();
  MassType? selectedType;
  final Map<String, bool> statusChanges = {};
  final Map<String, String> remarkChanges = {};
  final Map<String, DateTime?> celebratedOnChanges = {};
  bool saving = false;

  String get _dateKey =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final profile = ref.watch(userProfileProvider).asData?.value;
    final entries = ref.watch(yearEntriesProvider);
    final massTypes = ref.watch(massTypesProvider);

    return ResponsiveScaffold(
      selectedIndex: 0,
      userName: profile?.name ?? 'Priest',
      parishName: profile?.parish ?? '',
      dioceseName: profile?.diocese ?? '',
      dueCount: 0,
      child: entries.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) =>
            Center(child: Text('Could not load registrations: $error')),
        data: (allEntries) => massTypes.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, __) => Center(
            child: TextButton.icon(
              onPressed: () => refreshCurrentMassTypesProviders(ref),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Could not load Mass types. Tap to retry.'),
            ),
          ),
          data: (catalogue) => _buildContent(
            context,
            allEntries,
            catalogue.types,
            catalogueIsCached: catalogue.isCached,
          ),
        ),
      ),
    );
  }

  Widget _buildContent(
    BuildContext context,
    List<MassEntry> allEntries,
    List<MassType> allTypes, {
    required bool catalogueIsCached,
  }) {
    final colors = Theme.of(context).extension<RegisterColors>();
    final cholliyathTypes =
        allTypes
            .where(
              (type) =>
                  RegisterRepository.cholliyathDefaults.contains(type.name),
            )
            .toList()
          ..sort(
            (a, b) => RegisterRepository.cholliyathDefaults
                .indexOf(a.name)
                .compareTo(
                  RegisterRepository.cholliyathDefaults.indexOf(b.name),
                ),
          );
    final rows =
        selectedType == null
              ? <MassEntry>[]
              : allEntries
                    .where(
                      (entry) =>
                          entry.date == _dateKey &&
                          entry.type == selectedType!.name,
                    )
                    .toList()
          ..sort((a, b) {
            final byReceivedDate = a.date.compareTo(b.date);
            if (byReceivedDate != 0) return byReceivedDate;
            return (a.createdAt ?? DateTime(1970)).compareTo(
              b.createdAt ?? DateTime(1970),
            );
          });

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        if (catalogueIsCached)
          const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: Text(
              'Showing the last parish catalogue available offline. Changes are disabled until reconnected.',
              textAlign: TextAlign.center,
            ),
          ),
        Row(
          children: [
            IconButton(
              tooltip: selectedType == null
                  ? 'Back to Register'
                  : 'Back to Cholliyath types',
              onPressed: selectedType == null
                  ? () => context.go('/dashboard')
                  : () => setState(() {
                      selectedType = null;
                      statusChanges.clear();
                      remarkChanges.clear();
                      celebratedOnChanges.clear();
                    }),
              icon: const Icon(Icons.arrow_back_rounded),
            ),
            Expanded(
              child: Text(
                selectedType == null
                    ? AppStrings.text(context, 'Cholliyath', 'ചൊല്ലിയത്')
                    : AppStrings.massType(context, selectedType!.name),
                style: Theme.of(context).textTheme.headlineMedium,
              ),
            ),
          ],
        ),
        Text(
          selectedType == null
              ? AppStrings.text(
                  context,
                  'Mass registrations grouped by type. Select a type to record which Masses were celebrated.',
                  'മാസ് രജിസ്ട്രേഷനുകൾ തരം തിരിച്ച് കാണാം. ചൊല്ലിയത് രേഖപ്പെടുത്താൻ ഒരു തരം തിരഞ്ഞെടുക്കുക.',
                )
              : AppStrings.text(
                  context,
                  'Select a date to view registrations of this type, then tick each Mass celebrated.',
                  'ഈ തരത്തിലുള്ള രജിസ്ട്രേഷനുകൾ കാണാൻ തീയതി തിരഞ്ഞെടുക്കുക; ചൊല്ലിയവ ടിക്ക് ചെയ്യുക.',
                ),
        ),
        const SizedBox(height: 16),
        if (selectedType == null) ...[
          FilledButton.icon(
            onPressed: catalogueIsCached
                ? null
                : () => EntryFormModal.show(
                    context,
                    month: AppConstants.months[date.month - 1],
                    cholliyathMode: true,
                    initialDate: date,
                  ),
            icon: const Icon(Icons.add),
            label: Text(
              AppStrings.text(
                context,
                'Add Cholliyath Mass',
                'ചൊല്ലിയത് കുർബാന ചേർക്കുക',
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            '${AppStrings.text(context, 'Mass Types', 'കുർബാന തരങ്ങൾ')} · ${ref.read(selectedYearProvider)}',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 12),
          if (cholliyathTypes.isEmpty)
            const Center(child: Text('No Cholliyath Mass types are available.'))
          else
            LayoutBuilder(
              builder: (context, constraints) {
                final columns = constraints.maxWidth >= 700 ? 3 : 2;
                final spacing = 12.0;
                final cardWidth =
                    (constraints.maxWidth - spacing * (columns - 1)) / columns;
                return Wrap(
                  spacing: spacing,
                  runSpacing: spacing,
                  children: [
                    for (final type in cholliyathTypes)
                      SizedBox(
                        width: cardWidth,
                        child: _MassTypeCard(
                          type: type,
                          count: allEntries
                              .where((entry) => entry.type == type.name)
                              .length,
                          onTap: () => setState(() {
                            selectedType = type;
                            statusChanges.clear();
                            remarkChanges.clear();
                            celebratedOnChanges.clear();
                          }),
                        ),
                      ),
                  ],
                );
              },
            ),
          if (allEntries.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 18),
              child: Text(
                AppStrings.text(
                  context,
                  'No Mass registrations in ${ref.read(selectedYearProvider)} yet.',
                  'ഇതുവരെ ${ref.read(selectedYearProvider)}-ൽ കുർബാന രജിസ്ട്രേഷനുകളില്ല.',
                ),
                style: TextStyle(color: colors?.ink2),
              ),
            ),
        ] else ...[
          OutlinedButton.icon(
            onPressed: _pickDate,
            icon: const Icon(Icons.calendar_month_outlined),
            label: Text(_dateKey),
          ),
          const SizedBox(height: 10),
          Text(
            '${rows.length} ${AppStrings.text(context, 'registrations', 'രജിസ്ട്രേഷനുകൾ')}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (rows.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Text(
                AppStrings.text(
                  context,
                  'No registrations of this type for this date.',
                  'ഈ തീയതിയിൽ ഈ തരത്തിലുള്ള രജിസ്ട്രേഷനുകളില്ല.',
                ),
                textAlign: TextAlign.center,
              ),
            )
          else ...[
            const SizedBox(height: 8),
            for (var index = 0; index < rows.length; index++)
              _MassCelebrationCard(
                entry: rows[index],
                serial: index + 1,
                celebrated:
                    statusChanges[rows[index].id] ?? rows[index].celebrated,
                celebratedOn: celebratedOnChanges.containsKey(rows[index].id)
                    ? celebratedOnChanges[rows[index].id]
                    : rows[index].celebratedOn,
                remark: remarkChanges[rows[index].id] ?? rows[index].remark,
                onCelebratedChanged: (value) => setState(() {
                  final entry = rows[index];
                  statusChanges[entry.id] = value;
                  celebratedOnChanges[entry.id] = value
                      ? celebratedOnChanges[entry.id] ??
                            entry.celebratedOn ??
                            DateTime.now()
                      : null;
                }),
                onCelebratedDateChanged: (value) =>
                    setState(() => celebratedOnChanges[rows[index].id] = value),
                onRemarkChanged: (value) =>
                    remarkChanges[rows[index].id] = value,
              ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: saving || catalogueIsCached ? null : () => _save(rows),
              icon: saving
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.save_outlined),
              label: Text(
                saving
                    ? AppStrings.text(context, 'Saving…', 'സേവ് ചെയ്യുന്നു…')
                    : AppStrings.text(
                        context,
                        'Save Changes',
                        'മാറ്റങ്ങൾ സേവ് ചെയ്യുക',
                      ),
              ),
            ),
          ],
        ],
      ],
    );
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: date,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked == null || !mounted) return;
    setState(() {
      date = picked;
      statusChanges.clear();
      remarkChanges.clear();
      celebratedOnChanges.clear();
    });
    ref.read(selectedYearProvider.notifier).state = picked.year.toString();
    ref.invalidate(yearEntriesProvider);
  }

  Future<void> _save(List<MassEntry> rows) async {
    setState(() => saving = true);
    try {
      final repository = ref.read(registerRepositoryProvider);
      for (final entry in rows) {
        final status = statusChanges[entry.id];
        final remark = remarkChanges[entry.id];
        final hasCelebrationDateChange = celebratedOnChanges.containsKey(
          entry.id,
        );
        final newStatus = status ?? entry.celebrated;
        if (status != null || remark != null || hasCelebrationDateChange) {
          await repository.updateEntry(
            entry.copyWith(
              celebrated: newStatus,
              remark: remark ?? entry.remark,
              celebratedOn: celebratedOnChanges[entry.id],
              clearCelebratedOn: !newStatus,
            ),
          );
        }
      }
      ref.invalidate(yearEntriesProvider);
      ref.invalidate(monthEntriesProvider);
      ref.invalidate(reminderDatesProvider);
      if (mounted) {
        setState(() {
          statusChanges.clear();
          remarkChanges.clear();
          celebratedOnChanges.clear();
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppStrings.text(
                context,
                'Celebration details saved.',
                'ചൊല്ലിയത് വിവരങ്ങൾ സേവ് ചെയ്തു.',
              ),
            ),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not save: $error')));
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }
}

class _MassTypeCard extends StatelessWidget {
  const _MassTypeCard({
    required this.type,
    required this.count,
    required this.onTap,
  });

  final MassType type;
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<RegisterColors>();
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                AppStrings.massType(context, type.name),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 14),
              Text(
                '$count',
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                  color: colors?.wine,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                AppStrings.text(context, 'Masses received', 'ലഭിച്ച കുർബാനകൾ'),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: Icon(Icons.arrow_forward_rounded, color: colors?.wine),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MassCelebrationCard extends StatelessWidget {
  const _MassCelebrationCard({
    required this.entry,
    required this.serial,
    required this.celebrated,
    required this.celebratedOn,
    required this.remark,
    required this.onCelebratedChanged,
    required this.onCelebratedDateChanged,
    required this.onRemarkChanged,
  });

  final MassEntry entry;
  final int serial;
  final bool celebrated;
  final DateTime? celebratedOn;
  final String remark;
  final ValueChanged<bool> onCelebratedChanged;
  final ValueChanged<DateTime> onCelebratedDateChanged;
  final ValueChanged<String> onRemarkChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<RegisterColors>();
    final typeIndex = RegisterRepository.cholliyathDefaults.indexOf(entry.type);
    final amountApplicable = typeIndex >= 0 && typeIndex < 5;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 16,
                  backgroundColor: colors?.sheet2,
                  child: Text('$serial'),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    AppStrings.massType(context, entry.type),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                Text(
                  celebrated
                      ? AppStrings.text(context, 'Celebrated', 'ചൊല്ലിയത്')
                      : AppStrings.text(context, 'Pending', 'ബാക്കി'),
                  style: TextStyle(
                    color: celebrated ? colors?.celebrated : colors?.pending,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            if (entry.offeredBy.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 42, top: 4),
                child: Text(
                  '${AppStrings.text(context, 'Offered by', 'അർപ്പിച്ചത്')}: ${entry.offeredBy}',
                ),
              ),
            if (amountApplicable && entry.amount > 0)
              Padding(
                padding: const EdgeInsets.only(left: 42, top: 2),
                child: Text(
                  '${AppStrings.text(context, 'Amount', 'തുക')}: ₹${entry.amount.toStringAsFixed(2)}',
                ),
              ),
            CheckboxListTile(
              contentPadding: const EdgeInsets.only(left: 32),
              value: celebrated,
              onChanged: (value) => onCelebratedChanged(value ?? false),
              title: Text(AppStrings.text(context, 'Cholliyath', 'ചൊല്ലിയത്')),
              controlAffinity: ListTileControlAffinity.leading,
              dense: true,
            ),
            if (celebrated)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () async {
                    final selected = await showDatePicker(
                      context: context,
                      initialDate: celebratedOn ?? DateTime.now(),
                      firstDate: DateTime(2000),
                      lastDate: DateTime(2100),
                    );
                    if (selected != null) onCelebratedDateChanged(selected);
                  },
                  icon: const Icon(Icons.event_available_outlined),
                  label: Text(
                    celebratedOn == null
                        ? AppStrings.text(
                            context,
                            'Set celebrated date',
                            'ചൊല്ലിയ തീയതി ചേർക്കുക',
                          )
                        : '${AppStrings.text(context, 'Celebrated on', 'ചൊല്ലിയ തീയതി')}: ${AppDateUtils.formatDisplayDate(AppDateUtils.toLocalDateString(celebratedOn!))}',
                  ),
                ),
              ),
            TextFormField(
              key: ValueKey('cholliyath-remark-${entry.id}'),
              initialValue: remark,
              maxLength: AppConstants.maxRemarkLength,
              minLines: 1,
              maxLines: 2,
              onChanged: onRemarkChanged,
              decoration: InputDecoration(
                labelText: AppStrings.text(
                  context,
                  'Remark (optional)',
                  'വിശദീകരണം (നിർബന്ധമില്ല)',
                ),
                counterText: '',
                isDense: true,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
