import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/app_strings.dart';
import '../../../core/services/api_client.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/responsive_scaffold.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../register/presentation/register_providers.dart';
import '../../register/domain/mass_type.dart';
import '../../register/data/register_repository.dart';

class SettingsManagementScreen extends ConsumerWidget {
  const SettingsManagementScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(userProfileProvider).asData?.value;
    final currentUser = ref.watch(currentUserProvider);
    final parishId = currentUser?.parishId;
    final canManageMassTypes = currentUser?.isAdmin == true && parishId != null;
    final years = ref.watch(yearsProvider);
    final types = ref.watch(massTypesProvider);

    return ResponsiveScaffold(
      selectedIndex: 2,
      userName: profile?.name ?? 'Priest',
      parishName: profile?.parish ?? '',
      dioceseName: profile?.diocese ?? '',
      dueCount: 0,
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Row(children: [
              IconButton(onPressed: () => context.go('/settings'), icon: const Icon(Icons.arrow_back)),
              Text(AppStrings.text(context, 'Manage register', 'രജിസ്റ്റർ നിയന്ത്രിക്കുക'), style: Theme.of(context).textTheme.headlineMedium),
            ]),
            const SizedBox(height: 16),
            _SectionCard(
              title: AppStrings.text(context, 'Register years', 'രജിസ്റ്റർ വർഷങ്ങൾ'),
              child: years.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (error, _) => Text('${AppStrings.text(context, 'Could not load years', 'വർഷങ്ങൾ ലോഡ് ചെയ്യാനായില്ല')}: $error'),
                data: (items) => Column(children: items.map((year) => ListTile(
                  title: Text(year),
                  trailing: IconButton(
                    tooltip: AppStrings.text(context, 'Delete year', 'വർഷം ഇല്ലാതാക്കുക'),
                    icon: const Icon(Icons.delete_outline),
                    onPressed: items.length < 2 ? null : () => _deleteYear(context, ref, year),
                  ),
                )).toList()),
              ),
            ),
            const SizedBox(height: 16),
            _SectionCard(
              title: AppStrings.text(context, 'Mass Types', 'കുർബാന തരങ്ങൾ'),
              child: types.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (_, __) => TextButton.icon(
                  onPressed: () => refreshCurrentMassTypesProviders(ref),
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Could not load Mass Types. Tap to retry.'),
                ),
                data: (catalogue) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (catalogue.isCached)
                      const Padding(
                        padding: EdgeInsets.only(bottom: 8),
                        child: Text(
                          'Offline catalogue · read only. Reconnect to manage Mass Types.',
                        ),
                      ),
                    if (canManageMassTypes && !catalogue.isCached)
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          onPressed: () => _createType(context, ref, parishId),
                          icon: const Icon(Icons.add),
                          label: const Text('Add Mass Type'),
                        ),
                      ),
                    ...catalogue.types.map((type) => ListTile(
                      title: Text(AppStrings.massType(context, type.name)),
                      subtitle: type.isDefault ? const Text('Default') : null,
                      trailing: canManageMassTypes && !catalogue.isCached &&
                              !type.isDefault
                          ? Wrap(
                              spacing: 4,
                              children: [
                                IconButton(
                                  tooltip: 'Rename Mass Type',
                                  icon: const Icon(Icons.edit_outlined),
                                  onPressed: () => _renameType(
                                    context,
                                    ref,
                                    parishId,
                                    type,
                                  ),
                                ),
                                IconButton(
                                  tooltip: AppStrings.text(
                                    context,
                                    'Delete Mass Type',
                                    'കുർബാന തരം ഇല്ലാതാക്കുക',
                                  ),
                                  icon: const Icon(Icons.delete_outline),
                                  onPressed: () => _deleteType(
                                    context,
                                    ref,
                                    parishId,
                                    type,
                                  ),
                                ),
                              ],
                            )
                          : null,
                    )),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Future<void> _deleteYear(BuildContext context, WidgetRef ref, String year) async {
    final confirmed = await _confirm(context, 'Delete $year?', AppStrings.text(context, 'Only an empty year can be deleted.', 'മാസ്സ് എൻട്രികളില്ലാത്ത വർഷം മാത്രമേ ഇല്ലാതാക്കാനാകൂ.'));
    if (!confirmed || !context.mounted) return;
    try {
      await ref.read(registerRepositoryProvider).deleteYear(year);
      ref.invalidate(yearsProvider);
      ref.invalidate(yearEntriesProvider);
      if (context.mounted) _message(context, AppStrings.text(context, 'Year deleted.', 'വർഷം ഇല്ലാതാക്കി.'));
    } catch (error) {
      if (context.mounted) _message(context, error.toString());
    }
  }

  Future<void> _createType(
    BuildContext context,
    WidgetRef ref,
    String? parishId,
  ) async {
    if (parishId == null || !_canManageCurrentParish(ref, parishId)) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final name = await AppDialogs.promptText(
      context,
      title: 'Add Mass Type',
      hint: 'e.g. Wedding Mass',
      subtitle: 'Enter a Mass Type name.',
      maxLength: 100,
      validator: (value) => value == null || value.trim().isEmpty
          ? 'Name is required.'
          : value.trim().length > 100
              ? 'Name must be 100 characters or less.'
              : null,
    );
    if (name == null || !context.mounted) return;
    try {
      final fresh = ref.read(massTypesProvider).asData?.value;
      if (fresh == null || fresh.isCached ||
          !_canManageCurrentParish(ref, parishId)) {
        _message(context, 'Reconnect as a parish administrator to manage types.');
        return;
      }
      await ref.read(registerRepositoryProvider).createMassType(name);
      invalidateMassTypesInContainer(container, parishId);
      if (!context.mounted) return;
      _message(context, 'Mass Type created.');
    } catch (error) {
      if (context.mounted) _message(context, _massTypeErrorMessage(error));
    }
  }

  Future<void> _renameType(
    BuildContext context,
    WidgetRef ref,
    String? parishId,
    MassType type,
  ) async {
    if (parishId == null || type.isDefault ||
        !_canManageCurrentParish(ref, parishId)) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final name = await AppDialogs.promptText(
      context,
      title: 'Rename Mass Type',
      hint: type.name,
      subtitle: 'Enter the new name.',
      maxLength: 100,
      validator: (value) => value == null || value.trim().isEmpty
          ? 'Name is required.'
          : value.trim().length > 100
              ? 'Name must be 100 characters or less.'
              : null,
    );
    if (name == null || !context.mounted) return;
    try {
      final fresh = ref.read(massTypesProvider).asData?.value;
      if (fresh == null || fresh.isCached ||
          !_canManageCurrentParish(ref, parishId)) {
        _message(context, 'Reconnect as a parish administrator to manage types.');
        return;
      }
      await ref.read(registerRepositoryProvider).renameMassType(type.id, name);
      invalidateMassTypesInContainer(container, parishId);
      if (!context.mounted) return;
      _message(context, 'Mass Type renamed. Historical entries are unchanged.');
    } catch (error) {
      if (context.mounted) _message(context, _massTypeErrorMessage(error));
    }
  }

  Future<void> _deleteType(
    BuildContext context,
    WidgetRef ref,
    String? parishId,
    MassType type,
  ) async {
    if (parishId == null || type.isDefault ||
        !_canManageCurrentParish(ref, parishId)) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final confirmed = await _confirm(context, 'Delete ${type.name}?', AppStrings.text(context, 'Types used by existing entries cannot be deleted.', 'നിലവിലുള്ള എൻട്രികളിൽ ഉപയോഗിക്കുന്ന തരം ഇല്ലാതാക്കാനാകില്ല.'));
    if (!confirmed || !context.mounted) return;
    try {
      final fresh = ref.read(massTypesProvider).asData?.value;
      if (fresh == null || fresh.isCached ||
          !_canManageCurrentParish(ref, parishId)) {
        _message(context, 'Reconnect as a parish administrator to manage types.');
        return;
      }
      await ref.read(registerRepositoryProvider).deleteMassType(type.id);
      invalidateMassTypesInContainer(container, parishId);
      if (!context.mounted) return;
      if (context.mounted) _message(context, AppStrings.text(context, 'Mass Type deleted.', 'കുർബാന തരം ഇല്ലാതാക്കി.'));
    } catch (error) {
      if (context.mounted) _message(context, _massTypeErrorMessage(error));
    }
  }

  bool _canManageCurrentParish(WidgetRef ref, String parishId) {
    final user = ref.read(currentUserProvider);
    return user?.isAdmin == true && user?.parishId == parishId;
  }

  String _massTypeErrorMessage(Object error) {
    if (error is ApiException) {
      switch (error.code) {
        case 'MASS_TYPE_DUPLICATE':
          return 'A Mass Type with that name already exists in this parish.';
        case 'MASS_TYPE_DEFAULT':
          return 'Default Mass Types cannot be renamed or deleted.';
        case 'MASS_TYPE_IN_USE':
          return 'This Mass Type is used by existing entries and cannot be deleted.';
        case 'NETWORK_ERROR':
        case 'TIMEOUT':
          return 'The outcome could not be confirmed. Refresh Mass Types before retrying.';
      }
      if (error.statusCode == 401 || error.statusCode == 403) {
        return 'Only parish administrators can manage Mass Types.';
      }
      if (error.statusCode != null && error.statusCode! >= 500) {
        return 'The outcome could not be confirmed. Refresh Mass Types before retrying.';
      }
    }
    return 'Could not update Mass Types. Please try again.';
  }

  Future<bool> _confirm(BuildContext context, String title, String message) async =>
      await showDialog<bool>(context: context, builder: (context) => AlertDialog(
        title: Text(title), content: Text(message),
        actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete'))],
      )) ?? false;

  void _message(BuildContext context, String message) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.title, required this.child});
  final String title;
  final Widget child;
  @override
  Widget build(BuildContext context) => Card(child: Padding(
    padding: const EdgeInsets.all(16),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(title, style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 8),
      child,
    ]),
  ));
}

