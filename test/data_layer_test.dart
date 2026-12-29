import 'package:flutter_test/flutter_test.dart';
import 'package:mass_register/features/register/domain/mass_entry.dart';
import 'package:mass_register/features/register/domain/mass_type.dart';
import 'package:mass_register/features/register/domain/year_summary.dart';

void main() {
  group('MassEntry Validation (Supabase schema parity)', () {
    test('accepts valid entry', () {
      const entry = MassEntry(
        id: 'entry-1',
        year: '2026',
        month: 'October',
        date: '2026-10-31',
        type: 'Thanksgiving Mass',
        massTypeId: '33333333-3333-4333-8333-333333333333',
        remark: 'For the health of the family',
        amount: 500,
        celebrated: false,
      );

      expect(entry.validate(), isNull);
    });

    test('rejects invalid year', () {
      const entry = MassEntry(
        id: 'entry-1',
        year: '26',
        month: 'October',
        date: '2026-10-31',
        type: 'Thanksgiving Mass',
      );

      expect(entry.validate(), contains('Year must be a 4-digit number'));
    });

    test('rejects invalid month', () {
      const entry = MassEntry(
        id: 'entry-1',
        year: '2026',
        month: 'InvalidMonth',
        date: '2026-10-31',
        type: 'Thanksgiving Mass',
      );

      expect(entry.validate(), contains('valid English month name'));
    });

    test('rejects invalid date format', () {
      const entry = MassEntry(
        id: 'entry-1',
        year: '2026',
        month: 'October',
        date: '31-10-2026', // wrong format
        type: 'Thanksgiving Mass',
      );

      expect(entry.validate(), contains('YYYY-MM-DD'));
    });

    test('rejects empty mass type', () {
      const entry = MassEntry(
        id: 'entry-1',
        year: '2026',
        month: 'October',
        date: '2026-10-31',
        type: '   ',
      );

      expect(entry.validate(), contains('Please choose a Mass Type'));
    });

    test('rejects negative or excessive amount', () {
      const negativeEntry = MassEntry(
        id: 'entry-1',
        year: '2026',
        month: 'October',
        date: '2026-10-31',
        type: 'Mass',
        massTypeId: '33333333-3333-4333-8333-333333333333',
        amount: -50,
      );
      expect(negativeEntry.validate(), contains('Amount must be between 0 and 10,000,000'));

      const excessiveEntry = MassEntry(
        id: 'entry-2',
        year: '2026',
        month: 'October',
        date: '2026-10-31',
        type: 'Mass',
        massTypeId: '33333333-3333-4333-8333-333333333333',
        amount: 20000000,
      );
      expect(excessiveEntry.validate(), contains('Amount must be between 0 and 10,000,000'));
    });

    test('toUpdateMap contains all mandatory database columns', () {
      const entry = MassEntry(
        id: 'entry-1',
        year: '2026',
        month: 'October',
        date: '2026-10-31',
        type: 'Memorial Mass',
        remark: 'Soul of John',
        amount: 1000,
        celebrated: true,
      );

      final updateMap = entry.toUpdateMap();
      expect(
        updateMap.keys,
        containsAll(['register_year', 'register_month', 'mass_date', 'mass_type', 'remark', 'amount', 'celebrated']),
      );
      expect(updateMap['celebrated'], true);
      expect(updateMap['amount'], 1000.0);
    });
  });

  group('YearSummary Calculation', () {
    test('computes received, celebrated, pending, and total amount accurately', () {
      final entries = [
        const MassEntry(
          id: '1',
          year: '2026',
          month: 'January',
          date: '2026-01-05',
          type: 'Mass',
          amount: 500,
          celebrated: true,
        ),
        const MassEntry(
          id: '2',
          year: '2026',
          month: 'January',
          date: '2026-01-10',
          type: 'Mass',
          amount: 1000,
          celebrated: false,
        ),
        const MassEntry(
          id: '3',
          year: '2026',
          month: 'February',
          date: '2026-02-14',
          type: 'Wedding Anniversary',
          amount: 2500,
          celebrated: false,
        ),
      ];

      final summary = YearSummary.fromEntries('2026', entries);
      expect(summary.received, 3);
      expect(summary.celebrated, 1);
      expect(summary.pending, 2);
      expect(summary.totalAmount, 4000.0);

      // January checks
      expect(summary.months['January']?.count, 2);
      expect(summary.months['January']?.celebrated, 1);
      expect(summary.months['January']?.pending, 1);
      expect(summary.months['January']?.amount, 1500.0);

      // February checks
      expect(summary.months['February']?.count, 1);
      expect(summary.months['February']?.pending, 1);
      expect(summary.months['February']?.amount, 2500.0);

      // Empty month check
      expect(summary.months['March']?.isEmpty, true);
    });
  });

  group('MassType entity', () {
    test('serializes and deserializes', () {
      const type = MassType(
        id: '33333333-3333-4333-8333-333333333333',
        name: 'Thanksgiving Mass',
        isDefault: false,
      );
      final map = type.toJson();
      expect(map['name'], 'Thanksgiving Mass');

      final fromMap = MassType.fromJson(map);
      expect(fromMap.id, '33333333-3333-4333-8333-333333333333');
      expect(fromMap.name, 'Thanksgiving Mass');
    });
  });
}
