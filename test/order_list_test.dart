import 'package:bakequote_mobile/core/dates.dart';
import 'package:bakequote_mobile/features/auth/application/auth_controller.dart';
import 'package:bakequote_mobile/features/auth/domain/auth_models.dart';
import 'package:bakequote_mobile/features/availability/application/availability_controller.dart';
import 'package:bakequote_mobile/features/availability/availability.dart';
import 'package:bakequote_mobile/features/availability/domain/availability.dart';
import 'package:bakequote_mobile/features/baker/data/baker_operations_repository.dart';
import 'package:bakequote_mobile/features/baker/domain/baker_operations.dart';
import 'package:bakequote_mobile/features/baker/presentation/contacts_page.dart';
import 'package:bakequote_mobile/features/requests/application/request_controller.dart';
import 'package:bakequote_mobile/features/requests/domain/request.dart';
import 'package:bakequote_mobile/features/requests/presentation/order_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

RequestRecord order(int n) => RequestRecord(
  'id$n',
  'BQ-$n',
  'pending',
  '2026-12-25',
  'Bakery',
  'Cake',
  RequestInput(productId: 'p', date: '2027-01-10', name: 'Customer $n'),
  '',
  const [],
  const RequestEstimate(100, 0, 100, []),
  'Asia/Karachi',
  '',
  '',
);

class SignedOut extends AuthController {
  @override
  AuthViewState build() => const AuthViewState(phase: AuthPhase.signedOut);
}

class FakeCalendar implements AvailabilityRepository {
  @override
  Future<AvailabilityCalendar?> calendar(String code, String? start) async =>
      const AvailabilityCalendar(
        configured: true,
        timezone: 'Asia/Karachi',
        today: '2027-01-01',
        days: [
          AvailabilityDay('2027-01-01', 'available'),
          AvailabilityDay('2027-01-02', 'full'),
        ],
      );
  @override
  Future<AvailabilitySettings> settings(String businessId) async =>
      const AvailabilitySettings('Asia/Karachi', 1, 5, 1);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeContacts implements BakerOperationsRepository {
  final saved = <(String?, String)>[], deleted = <String>[];
  @override
  Future<void> saveContact({
    String? id,
    required String name,
    required String phone,
    String notes = '',
  }) async {
    if (phone == '1') throw const BakerOperationsFailure('Phone too short.');
    saved.add((id, name));
  }

  @override
  Future<void> deleteContact(String id) async => deleted.add(id);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('Dates and times read naturally', () {
    expect(longDate('2027-01-04'), 'Mon 4 Jan 2027');
    expect(longDate(''), '');
    expect(['00:05', '09:30', '12:00', '15:00'].map(clockTime), [
      '12:05 AM',
      '9:30 AM',
      '12:00 PM',
      '3:00 PM',
    ]);
  });

  testWidgets('The order list searches, filters and loads more pages', (
    tester,
  ) async {
    final asked = <(OrderQuery, String?)>[];
    tester.view.physicalSize = const Size(360, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          orderPageProvider.overrideWith((ref, page) async {
            asked.add(page);
            if (page.$1.search.isNotEmpty) return [];
            // The second page repeats one order that moved in between.
            return page.$2 == null
                ? [for (var n = 0; n < orderPageSize; n++) order(n)]
                : [order(19), order(20)];
          }),
        ],
        child: const MaterialApp(
          home: Scaffold(body: OrderListPage(businessId: 'bakery')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(OrderCard), findsNWidgets(20));
    await tester.tap(find.text('Show more orders'));
    await tester.pumpAndSettle();
    expect(asked.last.$2, 'id19');
    expect(find.byType(OrderCard), findsNWidgets(21));
    expect(find.text('Show more orders'), findsNothing);
    await tester.tap(find.text('Delivered'));
    await tester.pumpAndSettle();
    expect(
      (asked.last.$1.filter, asked.last.$2),
      (OrderFilter.delivered, null),
    );
    expect(orderSort(asked.last.$1), 'latest');
    asked.clear();
    for (final text in ['S', 'Sa', 'Sar']) {
      await tester.enterText(find.byType(TextField), text);
    }
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(asked.map((a) => a.$1.search), ['Sar']);
    expect(find.textContaining('No orders match'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('The baker calendar shows orders before the settings', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 3000);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(SignedOut.new),
          availabilityRepositoryProvider.overrideWithValue(FakeCalendar()),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: AvailabilityPanel(
                code: 'code',
                ownerId: 'owner',
                dayNotes: (first, count) => {'2027-01-02': '3 due, 1 new'},
                dayDetails: (date) => Text('Orders for $date'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Orders for 2027-01-01'), findsOneWidget);
    await tester.tap(
      find.bySemanticsLabel('Sat 2 Jan 2027, full, 3 due, 1 new'),
    );
    await tester.pumpAndSettle();
    final details = find.text('Orders for 2027-01-02');
    expect(
      tester.getTopLeft(details).dy,
      lessThan(tester.getTopLeft(find.text('Save availability')).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Contacts can be corrected, deleted and picked', (tester) async {
    final repository = FakeContacts();
    BakerContact? picked;
    Future<void> open(bool picking) async {
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            bakerOperationsRepositoryProvider.overrideWith(
              (ref) async => repository,
            ),
            bakerContactsProvider.overrideWith(
              (ref, search) async => [
                const BakerContact('c1', 'Hina', '0300', 'No nuts'),
              ],
            ),
          ],
          child: MaterialApp(
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () async => picked = await Navigator.push(
                  context,
                  MaterialPageRoute<BakerContact>(
                    builder: (_) => ContactsPage(picking: picking),
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hina'));
      await tester.pumpAndSettle();
    }

    await open(false);
    await tester.enterText(find.widgetWithText(TextField, 'Phone'), '1');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Phone too short.'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Phone'), '0301');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(repository.saved, [('c1', 'Hina')]);
    await tester.tap(find.text('Hina'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(repository.deleted, isEmpty);
    await tester.tap(find.text('Tap again to delete'));
    await tester.pumpAndSettle();
    expect(repository.deleted, ['c1']);
    await open(true);
    expect(picked?.name, 'Hina');
  });
}
