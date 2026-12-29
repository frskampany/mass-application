import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/notifications/local_mass_reminder_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/theme_provider.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../core/widgets/responsive_scaffold.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../register/presentation/register_providers.dart';
import '../../../core/l10n/app_strings.dart';
import '../../../core/l10n/app_language_provider.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});
  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _diocese = TextEditingController();
  final _parish = TextEditingController();
  bool _loaded = false,
      _saving = false,
      _reminders = false,
      _remindersLoading = true,
      _testReminderLoading = false;

  @override
  void initState() {
    super.initState();
    _loadReminderPreference();
  }

  Future<void> _loadReminderPreference() async {
    final service = LocalMassReminderService.instance;
    if (!mounted) return;
    setState(() {
      _reminders = service.enabled;
      _remindersLoading = false;
    });
  }

  Future<void> _setReminders(bool enabled) async {
    final service = LocalMassReminderService.instance;
    try {
      if (enabled) {
        final permissionGranted = await service.requestPermission();
        if (!permissionGranted) {
          await service.setEnabled(false);
          if (mounted) {
            setState(() => _reminders = false);
            AppToast.show(
              context,
              'Allow notifications in device settings to enable reminders.',
              type: ToastType.warning,
            );
          }
          return;
        }
      }
      await service.setEnabled(enabled);
      if (enabled) {
        ref.invalidate(reminderDatesProvider);
        final dates = await ref.read(reminderDatesProvider.future);
        await service.syncPendingDates(dates);
      }
      if (mounted) setState(() => _reminders = enabled);
    } catch (_) {
      if (mounted) {
        AppToast.show(
          context,
          'Could not update reminder settings.',
          type: ToastType.error,
        );
      }
    }
  }

  Future<void> _sendTestReminder() async {
    setState(() => _testReminderLoading = true);
    try {
      final scheduled = await LocalMassReminderService.instance
          .scheduleTestReminder();
      if (!mounted) return;
      setState(() => _testReminderLoading = false);
      AppToast.show(
        context,
        scheduled
            ? 'Test reminder scheduled for 2 minutes from now.'
            : 'Allow notifications in device settings to test reminders.',
        type: scheduled ? ToastType.success : ToastType.warning,
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _testReminderLoading = false);
      AppToast.show(
        context,
        'Could not schedule the test reminder.',
        type: ToastType.error,
      );
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _diocese.dispose();
    _parish.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final user = ref.read(currentUserProvider);
    if (user == null) return;
    setState(() => _saving = true);
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      await prefs.setString('maas_diocese', _diocese.text.trim());
      await ref.read(authRepositoryProvider).updateProfile(name: _name.text);
      ref.invalidate(userProfileProvider);
      if (mounted) {
        AppToast.show(context, 'Profile saved.', type: ToastType.success);
      }
    } catch (error) {
      if (mounted) {
        AppToast.show(
          context,
          error is StateError
              ? error.message
              : 'Could not save your profile. Try again.',
          type: ToastType.error,
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors =
        Theme.of(context).extension<RegisterColors>() ?? RegisterColors.light;
    final user = ref.watch(currentUserProvider);
    final profileAsync = ref.watch(userProfileProvider);
    final profile = profileAsync.asData?.value;
    if (!_loaded && profileAsync.hasValue) {
      _name.text = profile?.name ?? user?.email.split('@').first ?? '';
      _diocese.text =
          ref.read(sharedPreferencesProvider).getString('maas_diocese') ?? '';
      _parish.text = profile?.parishName ?? '';
      _loaded = true;
    }
    final themeMode = ref.watch(themeModeProvider);
    final language = ref.watch(appLanguageProvider);
    final displayName =
        profile?.name ??
        user?.email.split('@').first ??
        'Priest';
    return ResponsiveScaffold(
      selectedIndex: 2,
      userName: displayName,
      parishName: profile?.parishName ?? '',
      dioceseName: profile?.diocese ?? '',
      dueCount: 0,
      onSignOut: () async {
        final ok = await AppDialogs.confirm(
          context,
          title: 'Sign out',
          message: 'Sign out of Mass Register on this device?',
          confirmLabel: 'Sign out',
        );
        if (ok && mounted) await ref.read(authNotifierProvider.notifier).signOut();
      },
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 700),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      AppStrings.text(context, 'Settings', 'ക്രമീകരണങ്ങൾ'),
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
                        'Your details appear on every report',
                        'നിങ്ങളുടെ വിവരങ്ങൾ ഓരോ റിപ്പോർട്ടിലും കാണിക്കും',
                      ),
                      style: TextStyle(color: colors.ink2),
                    ),
                    if (profileAsync.isLoading)
                      const Padding(
                        padding: EdgeInsets.only(top: 12),
                        child: LinearProgressIndicator(),
                      ),
                    if (profileAsync.hasError)
                      TextButton.icon(
                        onPressed: () => ref.invalidate(userProfileProvider),
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text(
                          'Could not load profile. Tap to retry.',
                        ),
                      ),
                    const SizedBox(height: 24),
                    _Section(
                      title: AppStrings.text(
                        context,
                        'App language',
                        'ആപ്പിന്റെ ഭാഷ',
                      ),
                      icon: Icons.translate_rounded,
                      child: DropdownButtonFormField<String>(
                        initialValue: language.languageCode,
                        decoration: InputDecoration(
                          labelText: AppStrings.text(
                            context,
                            'Language',
                            'ഭാഷ',
                          ),
                        ),
                        items: [
                          const DropdownMenuItem(
                            value: 'en',
                            child: Text('English'),
                          ),
                          DropdownMenuItem(
                            value: 'ml',
                            child: Text(
                              AppStrings.text(context, 'Malayalam', 'മലയാളം'),
                            ),
                          ),
                        ],
                        onChanged: (value) {
                          if (value != null) {
                            ref
                                .read(appLanguageProvider.notifier)
                                .setLanguage(value);
                          }
                        },
                      ),
                    ),
                    const SizedBox(height: 14),
                    _Section(
                      title: 'Profile',
                      icon: Icons.person_outline_rounded,
                      child: Form(
                        key: _formKey,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _Field(
                              label: 'Full name',
                              controller: _name,
                              maxLength: AppConstants.maxNameLength,
                              validator: (v) => v == null || v.trim().isEmpty
                                  ? 'Name is required.'
                                  : null,
                            ),
                            const SizedBox(height: 14),
                            _Field(
                              label: 'Email',
                              initialValue: user?.email ?? '',
                              enabled: false,
                            ),
                            const SizedBox(height: 14),
                            _Field(
                              label: 'Diocese',
                              controller: _diocese,
                              maxLength: AppConstants.maxDioceseLength,
                            ),
                            const SizedBox(height: 14),
                            _Field(
                              label: 'Parish',
                              controller: _parish,
                              maxLength: AppConstants.maxParishLength,
                              enabled: false,
                            ),
                            const SizedBox(height: 18),
                            FilledButton(
                              onPressed:
                                  _saving ||
                                      user == null ||
                                      profileAsync.isLoading
                                  ? null
                                  : _save,
                              child: _saving
                                  ? const SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Text('Save profile'),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    _Section(
                      title: AppStrings.text(
                        context,
                        'Reminders',
                        'ഓർമ്മപ്പെടുത്തലുകൾ',
                      ),
                      icon: Icons.notifications_none_rounded,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            value: _reminders,
                            onChanged: _remindersLoading ? null : _setReminders,
                            title: Text(
                              AppStrings.text(
                                context,
                                'Mass reminders',
                                'കുർബാന ഓർമ്മപ്പെടുത്തലുകൾ',
                              ),
                            ),
                            subtitle: const Text(
                              'Reminders at 5:00 AM, 5:30 AM and 6:00 AM on days with pending Mass intentions.',
                            ),
                            secondary: Icon(
                              Icons.event_available_outlined,
                              color: colors.wine,
                            ),
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            onPressed: _testReminderLoading
                                ? null
                                : _sendTestReminder,
                            icon: _testReminderLoading
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(
                                    Icons.notifications_active_outlined,
                                  ),
                            label: Text(
                              AppStrings.text(
                                context,
                                'Send test notification (in 2 minutes)',
                                '2 മിനിറ്റിനുള്ളിൽ പരീക്ഷണ അറിയിപ്പ് അയക്കുക',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    _Section(
                      title: AppStrings.text(context, 'Appearance', 'രൂപഭാവം'),
                      icon: Icons.contrast_rounded,
                      child: SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        value: themeMode == ThemeMode.dark,
                        onChanged: (_) =>
                            ref.read(themeModeProvider.notifier).toggleTheme(),
                        title: Text(
                          AppStrings.text(
                            context,
                            'Dark appearance',
                            'ഡാർക്ക് മോഡ്',
                          ),
                        ),
                        subtitle: const Text(
                          'Choose a comfortable display for your device.',
                        ),
                        secondary: Icon(
                          themeMode == ThemeMode.dark
                              ? Icons.dark_mode_outlined
                              : Icons.light_mode_outlined,
                          color: colors.wine,
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    _Section(
                      title: 'App',
                      icon: Icons.info_outline_rounded,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            AppConstants.appName,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: colors.ink,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Parish Mass Intention Register',
                            style: TextStyle(color: colors.ink2),
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            onPressed: () => context.go('/settings/manage'),
                            icon: const Icon(Icons.manage_accounts_outlined),
                            label: Text(
                              AppStrings.text(
                                context,
                                'Manage years and Mass Types',
                                'വർഷങ്ങളും കുർബാന തരങ്ങളും നിയന്ത്രിക്കുക',
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            onPressed: () async {
                              final ok = await AppDialogs.confirm(
                                context,
                                title: 'Sign out',
                                message:
                                    'Sign out of Mass Register on this device?',
                                confirmLabel: 'Sign out',
                              );
                              if (ok && mounted) {
                                await ref
                                    .read(authRepositoryProvider)
                                    .signOut();
                              }
                            },
                            icon: const Icon(Icons.logout_rounded),
                            label: const Text('Sign out'),
                          ),
                        ],
                      ),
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

class _Section extends StatelessWidget {
  final String title;
  final IconData icon;
  final Widget child;
  const _Section({
    required this.title,
    required this.icon,
    required this.child,
  });
  @override
  Widget build(BuildContext context) {
    final c =
        Theme.of(context).extension<RegisterColors>() ?? RegisterColors.light;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(icon, color: c.wine, size: 20),
                const SizedBox(width: 9),
                Text(
                  title,
                  style: TextStyle(
                    fontFamily: AppTypography.fontBook,
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            child,
          ],
        ),
      ),
    );
  }
}

class _Field extends StatelessWidget {
  final String label;
  final TextEditingController? controller;
  final String? initialValue;
  final bool enabled;
  final int? maxLength;
  final String? Function(String?)? validator;
  const _Field({
    required this.label,
    this.controller,
    this.initialValue,
    this.enabled = true,
    this.maxLength,
    this.validator,
  });
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      TextFormField(
        controller: controller,
        initialValue: controller == null ? initialValue : null,
        enabled: enabled,
        maxLength: maxLength,
        validator: validator,
        decoration: const InputDecoration(counterText: ''),
      ),
    ],
  );
}
