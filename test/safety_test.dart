import 'package:bakequote_mobile/features/auth/application/auth_controller.dart';
import 'package:bakequote_mobile/features/auth/domain/auth_models.dart';
import 'package:bakequote_mobile/features/communication/data/communication_repository.dart';
import 'package:bakequote_mobile/features/communication/domain/communication.dart';
import 'package:bakequote_mobile/features/communication/presentation/order_review_panel.dart';
import 'package:bakequote_mobile/features/safety/data/safety_repository.dart';
import 'package:bakequote_mobile/features/safety/domain/safety.dart';
import 'package:bakequote_mobile/features/safety/presentation/blocked_page.dart';
import 'package:bakequote_mobile/features/safety/presentation/report_dialog.dart';
import 'package:bakequote_mobile/features/safety/presentation/reports_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class SignedOut extends AuthController {
  @override
  AuthViewState build() => const AuthViewState(phase: AuthPhase.signedOut);
}

class FakeSafety implements SafetyRepository {
  bool fail = false, resolved = false, hidden = false;
  final sent = <(String, String)>[], acted = <(String, String)>[];
  final people = [const BlockedPerson('b', 'Bilal', '2026-12-25T10:00:00Z')];

  @override
  Future<void> report(String orderId, String reason, String body) async {
    if (fail) throw const SafetyFailure('No connection.');
    sent.add((reason, body));
  }

  @override
  Future<List<BlockedPerson>> blocked() async => [...people];
  @override
  Future<void> unblock(String id) async =>
      people.removeWhere((p) => p.id == id);

  @override
  Future<ReportDetails> details(String id) async => ReportDetails(
    reason: 'harassment',
    body: 'Rude words',
    resolved: resolved,
    createdAt: '2026-12-25T10:00:00Z',
    reporter: 'baker',
    reference: 'BQ-1',
    productName: 'Cake',
    orderStatus: 'delivered',
    customer: (name: 'Sara', suspended: false),
    baker: (name: 'Bakery', suspended: false),
    review: (rating: 1, body: 'Bad', hidden: hidden),
    messages: [
      (from: 'customer', body: 'Hey', photos: 2, at: '2026-12-25T10:00:00Z'),
    ],
    actions: const [],
  );

  @override
  Future<void> act(String reportId, String action, String note) async {
    acted.add((action, note));
    if (action == 'hide_review') hidden = true;
    if (action == 'resolve') resolved = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeReviews implements CommunicationRepository {
  OrderReview? written;
  @override
  Future<OrderReview?> reviewOf(String orderId) async => written;
  @override
  Future<void> review(String orderId, int rating, String body) async =>
      written = (rating: rating, body: body, hidden: false);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Future<void> show(
    WidgetTester tester,
    Widget page, {
    FakeSafety? safety,
    FakeReviews? reviews,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(SignedOut.new),
          safetyRepositoryProvider.overrideWithValue(safety ?? FakeSafety()),
          communicationRepositoryProvider.overrideWith(
            (ref) async => reviews ?? FakeReviews(),
          ),
        ],
        child: MaterialApp(home: page),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a report needs a reason and words, and survives a failure', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final safety = FakeSafety()..fail = true;
    bool? result;
    await show(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async =>
                result = await showReportDialog(context, 'o'),
            child: const Text('Open'),
          ),
        ),
      ),
      safety: safety,
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send report'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Choose a reason'), findsOneWidget);
    await tester.ensureVisible(find.byType(DropdownButtonFormField<String>));
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text(reportReasons['harassment']!).last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Rude words');
    await tester.tap(find.text('Send report'));
    await tester.pumpAndSettle();
    expect(find.text('No connection.'), findsOneWidget);
    expect(find.text('Rude words'), findsOneWidget);
    safety.fail = false;
    await tester.tap(find.text('Send report'));
    await tester.pumpAndSettle();
    expect(safety.sent, [('harassment', 'Rude words')]);
    expect(result, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a blocked person can be unblocked', (tester) async {
    await show(tester, const BlockedPage());
    await tester.tap(find.text('Unblock'));
    await tester.pumpAndSettle();
    expect(find.text('Bilal is no longer blocked.'), findsOneWidget);
    expect(find.text('You have blocked nobody.'), findsOneWidget);
  });

  testWidgets('support acts on a report only with a note', (tester) async {
    tester.view.physicalSize = const Size(400, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final safety = FakeSafety();
    await show(tester, const ReportPage('r'), safety: safety);
    expect(find.textContaining('Hey [2 photos]'), findsOneWidget);
    await tester.tap(find.text('Hide review'));
    await tester.pumpAndSettle();
    final confirm = find.widgetWithText(FilledButton, 'Hide review');
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    await tester.enterText(find.byType(TextField), 'Insults');
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(safety.acted, [('hide_review', 'Insults')]);
    expect(find.text('Show review again'), findsOneWidget);
    expect(find.textContaining('(hidden)'), findsOneWidget);
  });

  testWidgets('a review is written once and then shown', (tester) async {
    final reviews = FakeReviews();
    await show(
      tester,
      const Scaffold(
        body: SingleChildScrollView(
          child: OrderReviewPanel(orderId: 'o', canWrite: true),
        ),
      ),
      reviews: reviews,
    );
    expect(find.textContaining('without your name'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'Lovely');
    await tester.tap(find.text('Submit review'));
    await tester.pumpAndSettle();
    expect(find.text('Your review'), findsOneWidget);
    expect(find.text('Lovely'), findsOneWidget);
    expect(find.text('Submit review'), findsNothing);
  });

  testWidgets('a baker sees no empty review form', (tester) async {
    await show(
      tester,
      const Scaffold(body: OrderReviewPanel(orderId: 'o', canWrite: false)),
    );
    expect(find.text('Submit review'), findsNothing);
  });
}
