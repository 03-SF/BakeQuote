import 'dart:typed_data';
import 'package:bakequote_mobile/core/config/backend_config.dart';
import 'package:bakequote_mobile/features/account/data/account_repository.dart';
import 'package:bakequote_mobile/features/account/domain/account.dart';
import 'package:bakequote_mobile/features/account/presentation/delete_account_page.dart';
import 'package:bakequote_mobile/features/auth/application/auth_controller.dart';
import 'package:bakequote_mobile/features/auth/domain/auth_models.dart';
import 'package:bakequote_mobile/features/requests/domain/request.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/fake_auth_repository.dart';

class FakeAccount implements AccountRepository {
  FakeAccount(this.overview);
  DeletionOverview overview;
  bool fail = false;
  @override
  Future<DeletionOverview> deletionOverview() async => overview;
  @override
  Future<Uint8List> export() async {
    if (fail) throw const UserFacingFailure('No connection.');
    return Uint8List.fromList([1, 2]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const ready = DeletionOverview(available: true, pending: 2, blocking: []);

  Future<ProviderContainer> show(
    WidgetTester tester,
    FakeAuthRepository auth,
    FakeAccount account, {
    String role = 'customer',
    SaveFile? save,
  }) async {
    tester.view.physicalSize = const Size(320, 2400);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final container = ProviderContainer(
      overrides: [
        backendConfigProvider.overrideWithValue(testLiveConfig),
        authRepositoryProvider.overrideWith((ref) async => auth),
        incomingAuthLinksProvider.overrideWithValue(const Stream.empty()),
        initialAuthLinkProvider.overrideWithValue(Future.value(null)),
        accountRepositoryProvider.overrideWithValue(account),
        if (save != null) saveFileProvider.overrideWithValue(save),
      ],
    );
    addTearDown(container.dispose);
    container.listen(authControllerProvider, (_, _) {});
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: DeleteAccountPage(role: role)),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  Future<void> confirm(WidgetTester tester, String password) async {
    await tester.enterText(find.byType(TextField), password);
    await tester.tap(find.text('Delete my account'));
    await tester.pumpAndSettle();
  }

  testWidgets('deleting needs the password and a second yes', (tester) async {
    final auth = FakeAuthRepository()..restored = alice;
    final container = await show(tester, auth, FakeAccount(ready));
    expect(
      find.text('You have 2 open requests. They will be closed.'),
      findsOneWidget,
    );
    await confirm(tester, '');
    expect(find.text('Enter your password.'), findsOneWidget);
    await confirm(tester, 'secret');
    await tester.tap(find.text('Keep my account'));
    await tester.pumpAndSettle();
    expect(auth.deletions, isEmpty);

    auth.deletionProblem = 'The password is not right.';
    await confirm(tester, 'wrong');
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('The password is not right.'), findsOneWidget);
    expect(container.read(authControllerProvider).phase, AuthPhase.signedIn);

    auth.deletionProblem = null;
    await confirm(tester, 'secret');
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(auth.deletions, ['alice']);
    final state = container.read(authControllerProvider);
    expect(state.phase, AuthPhase.signedOut);
    expect(state.identity, isNull);
    expect(state.message, 'Your account was deleted.');
    expect(state.busy, isFalse);
  });

  testWidgets(
    'agreed orders come first, and an unready server deletes nothing',
    (tester) async {
      final auth = FakeAuthRepository()..restored = alice;
      await show(
        tester,
        auth,
        FakeAccount(
          const DeletionOverview(
            available: true,
            pending: 0,
            blocking: [
              (
                id: 'o',
                reference: 'BQ-1',
                productName: 'Chocolate cake',
                serviceDate: '2027-01-04',
              ),
            ],
          ),
        ),
      );
      expect(find.text('Chocolate cake'), findsOneWidget);
      expect(find.text('BQ-1 · Mon 4 Jan 2027'), findsOneWidget);
      expect(find.text('Delete my account'), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await show(
        tester,
        auth,
        FakeAccount(
          const DeletionOverview(available: false, pending: 0, blocking: []),
        ),
        role: 'baker',
      );
      expect(
        find.text('Accounts cannot be deleted right now. Try again later.'),
        findsOneWidget,
      );
      expect(find.text('Delete my account'), findsNothing);
    },
  );

  testWidgets('the data file is saved, cancelled or fails with words', (
    tester,
  ) async {
    final saved = <(String, int)>[];
    var keep = true;
    final account = FakeAccount(ready);
    await show(
      tester,
      FakeAuthRepository()..restored = alice,
      account,
      save: (name, bytes, _) async {
        if (keep) saved.add((name, bytes.length));
        return keep;
      },
    );
    Future<void> tap() async {
      await tester.tap(find.text('Download my data'));
      await tester.pumpAndSettle();
    }

    await tap();
    expect(saved.single.$1, matches(r'^bakequote-data-\d{4}-\d\d-\d\d\.json$'));
    expect(find.text('Your file is ready.'), findsOneWidget);
    keep = false;
    await tap();
    expect(find.text('Nothing was saved.'), findsOneWidget);
    account.fail = true;
    await tap();
    expect(find.text('No connection.'), findsOneWidget);
  });

  test('order history is written in words', () {
    expect(orderEventLabel('status_baking', const {}), 'Baking started');
    expect(
      orderEventLabel('rescheduled', const {
        'old_date': '2027-01-04',
        'new_date': '2027-01-05',
      }),
      'Moved from Mon 4 Jan 2027 to Tue 5 Jan 2027',
    );
    expect(orderEventLabel('something_new', const {}), 'Updated');
  });
}
