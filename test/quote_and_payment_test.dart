import 'package:bakequote_mobile/core/money.dart';
import 'package:bakequote_mobile/features/auth/application/auth_controller.dart';
import 'package:bakequote_mobile/features/auth/domain/auth_models.dart';
import 'package:bakequote_mobile/features/baker/data/baker_operations_repository.dart';
import 'package:bakequote_mobile/features/baker/domain/baker_operations.dart';
import 'package:bakequote_mobile/features/baker/presentation/baker_operations_page.dart';
import 'package:bakequote_mobile/features/orders/data/order_repository.dart';
import 'package:bakequote_mobile/features/orders/domain/order_rules.dart';
import 'package:bakequote_mobile/features/orders/domain/order_sync.dart';
import 'package:bakequote_mobile/features/requests/application/request_controller.dart';
import 'package:bakequote_mobile/features/requests/domain/request.dart';
import 'package:bakequote_mobile/features/requests/presentation/request_pages.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class SignedIn extends AuthController {
  SignedIn(this.role);
  final String role;
  @override
  AuthViewState build() => AuthViewState(
    phase: AuthPhase.signedIn,
    identity: Identity(role, '$role@example.test', verified: true),
    profile: AccountProfile(id: role, name: role, phone: '', experience: role),
  );
}

class FakeOrders implements OrderRepository {
  FakeOrders([this.operations]);
  final FakeOperations? operations;
  final sent = <Map<String, dynamic>>[];
  @override
  Future<int> received(String orderId) async => operations?.amount ?? 0;
  @override
  Future<Map<String, dynamic>> reviseQuote({
    required String orderId,
    required int expectedVersion,
    required Map<String, dynamic> estimate,
    required String reason,
    required int validDays,
  }) async {
    sent.add({'total': estimate['total_paisa'], 'days': validDays});
    return {};
  }

  @override
  Future<Map<String, dynamic>> transition({
    required String orderId,
    required int expectedVersion,
    required OrderStatus status,
    required String operationId,
  }) async => {};

  @override
  Future<OrderSyncResult> synchronize({
    int afterSequence = 0,
    int limit = 100,
  }) async => const OrderSyncResult(1, []);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeOperations implements BakerOperationsRepository {
  int amount = 0;
  final manualTotals = <int>[];
  final manualIds = <String>[];
  bool loseReply = false;
  @override
  String newOperationId() => 'operation-${ids++}';
  int ids = 0;
  @override
  Future<void> addManualOrder({
    required String operationId,
    required String name,
    required String phone,
    required DateTime date,
    required int totalPaisa,
    String product = '',
    String notes = '',
    bool acknowledgeLeadTime = false,
  }) async {
    manualIds.add(operationId);
    if (loseReply) throw StateError('Connection lost');
    manualTotals.add(totalPaisa);
  }

  @override
  Future<void> recordAdvance(String orderId, int amountPaisa) async =>
      amount = amountPaisa;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

RequestRecord record({String status = 'pending', int? agreed}) => RequestRecord(
  'order',
  'BQ-1',
  status,
  '2026-12-25',
  'Bakery',
  'Cake',
  const RequestInput(productId: 'product', date: '2027-01-10'),
  '2 lb',
  const [],
  const RequestEstimate(410000, 0, 410000, []),
  'Asia/Karachi',
  '',
  '',
  currentQuoteVersion: 2,
  agreedQuoteVersion: agreed,
  total: 580000,
);

List<Map<String, dynamic>> quotes({required bool expired}) => [
  {
    'version': 1,
    'estimate': {'total_paisa': 410000},
  },
  {
    'version': 2,
    'estimate': {'total_paisa': 580000},
    'reason': 'Flowers',
    'valid_until': '2026-12-28',
    'expires_at': DateTime.now()
        .add(Duration(hours: expired ? -1 : 1))
        .toUtc()
        .toIso8601String(),
  },
];

Future<void> pump(
  WidgetTester tester,
  Widget child, {
  String role = 'baker',
  bool expired = false,
  FakeOrders? orders,
  FakeOperations? operations,
  Future<List<Map<String, dynamic>>> Function()? loadQuotes,
  void Function()? day,
  double width = 420,
}) async {
  tester.view.physicalSize = Size(width, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        authControllerProvider.overrideWith(() => SignedIn(role)),
        orderRepositoryProvider.overrideWith(
          (ref) async => orders ?? FakeOrders(operations),
        ),
        bakerOperationsRepositoryProvider.overrideWith(
          (ref) async => operations ?? FakeOperations(),
        ),
        requestDetailProvider.overrideWith((ref, id) async => record()),
        requestEventsProvider.overrideWith((ref, id) async => []),
        orderPageProvider.overrideWith((ref, page) async => []),
        orderQuotesProvider.overrideWith(
          (ref, id) async => loadQuotes == null
              ? quotes(expired: expired)
              : await loadQuotes(),
        ),
        orderScheduleProvider.overrideWith(
          (ref, id) async => {
            'date': '2027-01-10',
            'time': null,
            'timezone': 'Asia/Karachi',
          },
        ),
        orderCancellationProvider.overrideWith((ref, id) async => null),
        bakerTodayProvider.overrideWith((ref, date) async {
          day?.call();
          return const BakerDay(date: '', timezone: '', pending: 0, orders: []);
        }),
      ],
      child: MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder field(String label) => find.widgetWithText(TextField, label);

void main() {
  test('Rupees are read the way people type them', () {
    expect(parsePkr('5800'), 580000);
    expect(parsePkr('5,800'), 580000);
    expect(parsePkr('1,00,000.50'), 10000050);
    for (final input in ['5,80', '5,8000', ',800', '5 800', 'PKR 5']) {
      expect(tryParsePkr(input), isNull, reason: input);
    }
  });

  test('Balance is described for unpaid, paid and overpaid orders', () {
    expect(balanceText(580000, 200000), 'Balance to collect: PKR 3800.00');
    expect(balanceText(580000, 580000), 'Paid in full');
    expect(
      balanceText(580000, 600000),
      'Received PKR 200.00 more than the price',
    );
  });

  test('A quote expires exactly at its end, and an estimate never does', () {
    final end = DateTime.utc(2026, 12, 28, 19);
    final text = end.toIso8601String();
    expect(
      quoteHasExpired(text, end.subtract(const Duration(seconds: 1))),
      isFalse,
    );
    expect(quoteHasExpired(text, end), isTrue);
    expect(quoteHasExpired(null, end), isFalse);
  });

  testWidgets('Typing 5800 sends a PKR 5,800 quote valid for 3 days', (
    tester,
  ) async {
    final orders = FakeOrders();
    await pump(
      tester,
      OrderActionPanel(orderId: 'order', record: record()),
      orders: orders,
    );
    await tester.enterText(field('Exact quote (PKR)'), '5800');
    await tester.enterText(field('Quote revision reason'), 'Flowers');
    await tester.tap(find.text('Issue exact quote'));
    await tester.pumpAndSettle();
    expect(orders.sent, [
      {'total': 580000, 'days': 3},
    ]);
    await tester.enterText(field('Valid for (days)'), '31');
    await tester.tap(find.text('Issue exact quote'));
    await tester.pumpAndSettle();
    expect(orders.sent, hasLength(1));
    expect(find.text('A quote can be valid for 1 to 30 days.'), findsOneWidget);
  });

  testWidgets(
    'An expired quote cannot be agreed, but one agreed in time is confirmed',
    (tester) async {
      for (final expired in [false, true]) {
        final shown = expired ? findsNothing : findsOneWidget;
        await pump(
          tester,
          OrderActionPanel(orderId: 'order', record: record()),
          role: 'customer',
          expired: expired,
        );
        expect(find.text('Acknowledge exact quote'), shown);
        expect(find.text('Valid until the end of 2026-12-28.'), shown);
        expect(find.text('Withdraw request'), findsOneWidget);
        await pump(
          tester,
          OrderActionPanel(orderId: 'order', record: record(agreed: 2)),
          expired: expired,
        );
        expect(find.text('Confirm production order'), findsOneWidget);
        expect(find.textContaining('Send a new quote'), findsNothing);
        await pump(
          tester,
          OrderActionPanel(orderId: 'order', record: record()),
          expired: expired,
        );
        expect(find.text('Confirm production order'), findsNothing);
        expect(
          find.textContaining('Send a new quote to continue'),
          expired ? findsOneWidget : findsNothing,
        );
      }
    },
  );

  testWidgets('Expiry does not affect an order that is already confirmed', (
    tester,
  ) async {
    await pump(
      tester,
      OrderActionPanel(
        orderId: 'order',
        record: record(status: 'confirmed', agreed: 2),
      ),
      expired: true,
    );
    expect(find.textContaining('expired'), findsNothing);
    expect(find.text('Start baking'), findsOneWidget);
  });

  testWidgets('Refresh from server also loads the newest quote', (
    tester,
  ) async {
    var loads = 0;
    await pump(
      tester,
      Column(
        children: [
          OrderActionPanel(orderId: 'order', record: record()),
          const OrderSynchronizationPanel(orderId: 'order'),
        ],
      ),
      role: 'customer',
      loadQuotes: () async => loads++ == 0
          ? [quotes(expired: false).first]
          : quotes(expired: false),
    );
    final agree = find.widgetWithText(FilledButton, 'Acknowledge exact quote');
    expect(tester.widget<FilledButton>(agree).onPressed, isNull);
    await tester.tap(find.text('Refresh from server'));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(agree).onPressed, isNotNull);
  });

  testWidgets('Recording money received updates the balance', (tester) async {
    final operations = FakeOperations();
    await pump(
      tester,
      BakerPrivateOperationsPanel(orderId: 'order', record: record()),
      operations: operations,
    );
    expect(find.textContaining('collect: PKR 5800.00'), findsOneWidget);
    final input = field('Total received so far (PKR)');
    await tester.enterText(input, '2,000');
    await tester.tap(find.text('Save amount received'));
    await tester.pumpAndSettle();
    expect(operations.amount, 200000);
    expect(find.textContaining('collect: PKR 3800.00'), findsOneWidget);
    await tester.enterText(input, '5801');
    await tester.tap(find.text('Save amount received'));
    await tester.pumpAndSettle();
    expect(operations.amount, 200000);
    expect(
      find.text('The amount cannot be more than the price, PKR 5800.00.'),
      findsOneWidget,
    );
  });

  testWidgets('The day view behind an order follows payments and status', (
    tester,
  ) async {
    var loads = 0;
    await pump(
      tester,
      Column(
        children: [
          Consumer(
            builder: (_, ref, _) =>
                Text('Day loads: ${ref.watch(bakerTodayProvider(null)).value}'),
          ),
          OrderActionPanel(
            orderId: 'order',
            record: record(status: 'confirmed', agreed: 2),
          ),
          BakerPrivateOperationsPanel(orderId: 'order', record: record()),
        ],
      ),
      day: () => loads++,
    );
    expect(loads, 1);
    await tester.enterText(field('Total received so far (PKR)'), '2000');
    await tester.tap(find.text('Save amount received'));
    await tester.pumpAndSettle();
    expect(loads, 2);
    await tester.tap(find.text('Start baking'));
    await tester.pumpAndSettle();
    expect(loads, 3);
  });

  testWidgets('A manual order is priced in rupees and added only once', (
    tester,
  ) async {
    final operations = FakeOperations()..loseReply = true;
    await pump(
      tester,
      const SizedBox(height: 2000, child: BakerTodayPage()),
      operations: operations,
    );
    await tester.enterText(field('Customer name'), 'Walk-in');
    await tester.enterText(field('Final price (PKR)'), '2500');
    await tester.tap(find.text('Choose service date'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add order'));
    await tester.pumpAndSettle();
    expect(find.textContaining('it will not be added twice'), findsOneWidget);
    operations.loseReply = false;
    await tester.tap(find.text('Add order'));
    await tester.pumpAndSettle();
    expect(find.text('Order added.'), findsOneWidget);
    expect(operations.manualIds, ['operation-0', 'operation-0']);
    await tester.tap(find.text('Add order'));
    await tester.pumpAndSettle();
    expect(operations.manualTotals, [250000]);
  });

  testWidgets('Quote and payment forms fit a small phone with large text', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pump(
      tester,
      Column(
        children: [
          OrderActionPanel(orderId: 'order', record: record(agreed: 2)),
          BakerPrivateOperationsPanel(orderId: 'order', record: record()),
        ],
      ),
      width: 320,
    );
    expect(tester.takeException(), isNull);
    expect(find.textContaining('Balance to collect'), findsOneWidget);
  });

  testWidgets('A cancelled order shows no balance to collect', (tester) async {
    await pump(
      tester,
      BakerPrivateOperationsPanel(
        orderId: 'order',
        record: record(status: 'cancelled'),
      ),
      operations: FakeOperations()..amount = 200000,
    );
    expect(find.textContaining('PKR 2000.00'), findsOneWidget);
    expect(find.textContaining('nothing is due'), findsOneWidget);
    expect(find.textContaining('Balance to collect'), findsNothing);
  });
}
