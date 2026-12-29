import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mass_register/core/services/api_client.dart';
import 'package:mass_register/features/auth/domain/user_profile.dart';
import 'package:mass_register/features/auth/presentation/auth_providers.dart';
import 'package:mass_register/features/register/data/register_repository.dart';
import 'package:mass_register/features/register/domain/mass_type.dart';
import 'package:mass_register/features/register/presentation/register_providers.dart';
import 'package:mass_register/features/register/presentation/widgets/entry_form_modal.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeRegisterRepository extends RegisterRepository {
  _FakeRegisterRepository(SharedPreferences prefs)
      : super(apiClient: ApiClient(), prefs: prefs);

  final List<MassType> types = [
    const MassType(
      id: '33333333-3333-4333-8333-333333333333',
      name: 'ഒരു കുർബാന',
      isDefault: true,
    ),
  ];
  int createCalls = 0;

  @override
  Future<MassType> createMassType(String name) async {
    createCalls++;
    const createdId = '44444444-4444-4444-8444-444444444444';
    final created = MassType(id: createdId, name: name, isDefault: false);
    types.add(created);
    return created;
  }

  @override
  Future<MassTypeCatalogue> getMassTypes(String parishId) async =>
      MassTypeCatalogue(
        parishId: parishId,
        types: types,
        isCached: false,
      );
}

const _adminId = '11111111-1111-4111-8111-111111111111';
const _parishId = '22222222-2222-4222-8222-222222222222';

void main() {
  testWidgets(
    'adding a Mass type closes its prompt safely and refreshes the list',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final repository = _FakeRegisterRepository(prefs);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            registerRepositoryProvider.overrideWithValue(repository),
          currentUserProvider.overrideWithValue(
            const UserProfile(
              id: _adminId,
              name: 'Test Admin',
              email: 'admin@parish.test',
              role: 'admin',
              parishId: _parishId,
              parishName: 'Test Parish',
            ),
          ),
            massTypesProvider.overrideWith(
            (ref) => repository.getMassTypes(_parishId),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(body: EntryFormModal(month: 'January')),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));

      await tester.ensureVisible(find.text('Add Mass Type'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Add Mass Type'));
      await tester.pump(const Duration(milliseconds: 500));

      await tester.enterText(find.byType(TextFormField).last, 'Wedding Mass');
      await tester.tap(find.widgetWithText(ElevatedButton, 'Save'));
      // The entry form contains an indeterminate progress indicator while
      // the provider refreshes. Pump bounded frames instead of waiting for
      // every animation in the underlying form to settle.
      for (var frame = 0; frame < 20; frame++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (find.text('Wedding Mass').evaluate().isNotEmpty) break;
      }

      expect(repository.createCalls, 1);
      expect(repository.types.any((type) => type.name == 'Wedding Mass'), isTrue);
      expect(find.text('Wedding Mass'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
