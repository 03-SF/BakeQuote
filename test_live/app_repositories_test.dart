// Runs the app's own repositories against the local Supabase stack, using the
// accounts created by scripts/verify_journey.py. Not part of `flutter test`:
//
//   python3 scripts/verify_journey.py --accounts-file build/accounts.json
//   BQ_ACCOUNTS=build/accounts.json flutter test test_live
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:bakequote_mobile/features/account/data/account_repository.dart';
import 'package:bakequote_mobile/features/auth/data/supabase_auth_repository.dart';
import 'package:bakequote_mobile/features/baker/data/baker_operations_repository.dart';
import 'package:bakequote_mobile/features/communication/application/live_updates.dart';
import 'package:bakequote_mobile/features/communication/data/communication_repository.dart';
import 'package:bakequote_mobile/features/discovery/data/discovery_repository.dart';
import 'package:bakequote_mobile/features/orders/data/order_repository.dart';
import 'package:bakequote_mobile/features/orders/domain/order_rules.dart';
import 'package:bakequote_mobile/features/requests/data/request_repository.dart';
import 'package:bakequote_mobile/features/requests/domain/request.dart';
import 'package:bakequote_mobile/features/safety/data/safety_repository.dart';
import 'package:bakequote_mobile/core/config/backend_config.dart';
import 'package:bakequote_mobile/core/live_changes.dart';
import 'package:bakequote_mobile/features/auth/application/auth_controller.dart';
import 'package:bakequote_mobile/features/auth/domain/auth_models.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide AuthState;

/// Stands in for the sign-in screens: this test signs in with the client.
class SignedIn extends AuthController {
  SignedIn(this.client);
  final SupabaseClient client;
  @override
  AuthViewState build() => AuthViewState(
    phase: AuthPhase.signedIn,
    identity: Identity(client.auth.currentUser!.id, 'x', verified: true),
  );
}

void main() {
  // The live connection also watches the app returning to the foreground.
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  final accounts =
      jsonDecode(File(Platform.environment['BQ_ACCOUNTS']!).readAsStringSync())
          as Map<String, dynamic>;
  final config =
      jsonDecode(File('config/local.json').readAsStringSync())
          as Map<String, dynamic>;

  Future<SupabaseClient> signIn(String who) async {
    final client = SupabaseClient(
      config['SUPABASE_URL'],
      config['SUPABASE_PUBLISHABLE_KEY'],
      authOptions: const AuthClientOptions(
        authFlowType: AuthFlowType.implicit,
        autoRefreshToken: false,
      ),
    );
    addTearDown(client.dispose);
    await client.auth.signInWithPassword(
      email: accounts[who]['email'],
      password: accounts[who]['password'],
    );
    return client;
  }

  Future<SupabaseRequestRepository> requests(SupabaseClient client) async {
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({});
    return SupabaseRequestRepository(
      client,
      await SharedPreferences.getInstance(),
      client.auth.currentUser!.id,
      'local',
    );
  }

  OrderQuery query(
    OrderFilter filter, {
    String? businessId,
    String search = '',
    String? date,
  }) => (
    businessId: businessId,
    filter: filter,
    search: search,
    date: date,
    newestFirst: false,
  );

  Future<List<RequestRecord>> everyOrder(
    RequestRepository repo,
    OrderQuery query,
  ) async {
    final all = <RequestRecord>[];
    while (true) {
      final page = await repo.orders(
        query,
        after: all.isEmpty ? null : all.last.id,
      );
      all.addAll(page);
      if (page.length < 20) return all;
    }
  }

  test('customer lists and opens every order', () async {
    final repo = await requests(await signIn('customer'));
    final all = [
      for (final filter in OrderFilter.forCustomer)
        ...await everyOrder(repo, query(filter)),
    ];
    expect(all.length, greaterThan(10));
    expect(all.map((o) => o.id).toSet().length, all.length);
    for (final order in all) {
      expect((await repo.order(order.id)).reference, order.reference);
    }
  });

  test('baker lists orders when one of them is a manual order', () async {
    final repo = await requests(await signIn('baker'));
    final business = accounts['baker']['business'] as String;
    final all = await everyOrder(
      repo,
      query(OrderFilter.active, businessId: business),
    );
    expect(all.map((o) => o.id), contains(accounts['manual']));
    final dates = [for (final order in all) order.input.date];
    expect(dates, [...dates]..sort());
    final found = await repo.orders(
      query(OrderFilter.active, businessId: business, search: 'walk'),
    );
    expect(found.single.id, accounts['manual']);
    final operations = BakerOperationsRepository(
      repo.client,
      repo.user,
      business,
    );
    final days = await operations.orderDays(found.single.input.date, 1);
    expect(days[found.single.input.date]!.booked, greaterThan(0));
  });

  test('baker opens a manual order', () async {
    final client = await signIn('baker');
    final order = await (await requests(client)).order(accounts['manual']);
    expect(order.status, 'confirmed');
    expect(order.estimate.total, 250000);
    expect(order.businessName, "Ayesha's Bakery");
    final orders = OrderRepository(client, client.auth.currentUser!.id);
    expect((await orders.schedule(order.id))['timezone'], 'Asia/Karachi');
    await orders.quotes(order.id);
    await (await requests(client)).events(order.id);
  });

  test('baker day view, contacts and chat load', () async {
    final client = await signIn('baker');
    final user = client.auth.currentUser!.id;
    final operations = BakerOperationsRepository(
      client,
      user,
      accounts['baker']['business'],
    );
    await operations.today();
    final contact = (await operations.contacts(search: '311')).single;
    expect(contact.name, 'Walk-in');
    await expectLater(
      operations.saveContact(name: 'Copy', phone: contact.phone),
      throwsA(
        isA<BakerOperationsFailure>().having(
          (e) => e.message,
          'message',
          contains('already exists'),
        ),
      ),
    );
    final chat = CommunicationRepository(client, user);
    expect(await chat.notifications(), isNotEmpty);
  });

  test('two accounts chat live and a third hears nothing', () async {
    final order = accounts['chat'] as String;
    // Bilal's order; Ayesha is the stranger here.
    final [customer, baker, other] = [
      for (final who in ['customer', 'other', 'baker']) await signIn(who),
    ];
    CommunicationRepository chat(SupabaseClient client) =>
        CommunicationRepository(client, client.auth.currentUser!.id);
    final heard = <String, List<String>>{};
    Future<ProviderContainer> listen(String who, SupabaseClient client) async {
      final joined = Completer<void>();
      final container = ProviderContainer(
        overrides: [
          backendConfigProvider.overrideWithValue(
            BackendConfig(
              mode: 'live',
              url: config['SUPABASE_URL'],
              publishableKey: config['SUPABASE_PUBLISHABLE_KEY'],
            ),
          ),
          supabaseClientProvider.overrideWithValue(client),
          authControllerProvider.overrideWith(() => SignedIn(client)),
        ],
      );
      addTearDown(container.dispose);
      heard[who] = [];
      container
        ..listen(liveChangesProvider, (before, change) {
          final id = change.orderId;
          if (id == null) {
            if (!joined.isCompleted) joined.complete();
          } else {
            heard[who]!.add(
              change.messages == before?.messages ? 'update $id' : id,
            );
          }
        })
        ..listen(liveUpdatesProvider, (_, _) {})
        ..listen(chatProvider(order), (_, _) {}, onError: (_, _) {});
      await joined.future.timeout(const Duration(seconds: 15));
      return container;
    }

    final containers = [
      await listen('customer', customer),
      await listen('baker', baker),
      await listen('other', other),
    ];
    final repository = chat(customer);
    final photo = await repository.uploadPhoto(
      order,
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
      ),
    );
    final id = repository.newMessageId();
    for (var retry = 0; retry < 2; retry++) {
      await repository.send(
        order,
        messageId: id,
        body: 'Live hello',
        photos: [photo],
      );
    }
    for (var i = 0; i < 50 && heard['baker']!.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(heard, {
      'customer': [order],
      'baker': [order],
      'other': <String>[],
    });
    final shown = containers[1].read(chatProvider(order)).requireValue.messages;
    expect(shown.last.body, 'Live hello');
    expect(shown.last.photos, [photo]);
    expect(await chat(baker).photoUrl(photo), startsWith('http'));
    await expectLater(chat(other).photoUrl(photo), throwsA(anything));
    expect(await chat(other).messages(order), isEmpty);
    expect((await chat(baker).conversations()).first.lastText, 'Live hello');

    // An order step reaches the other person only.
    await OrderRepository(
      customer,
      customer.auth.currentUser!.id,
    ).recordAgreement(orderId: order, quoteVersion: 1, basis: 'I agree');
    for (var i = 0; i < 50 && heard['baker']!.length < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(heard, {
      'customer': [order],
      'baker': [order, 'update $order'],
      'other': <String>[],
    });
    final update = (await chat(baker).notifications()).first;
    expect(
      (update.kind, update.orderId, update.read),
      ('quote_agreed', order, false),
    );
  });

  test('quote dates and money received load for an app order', () async {
    final client = await signIn('baker');
    final user = client.auth.currentUser!.id;
    final id = accounts['order'] as String;
    final orders = OrderRepository(client, user);
    final quotes = await orders.quotes(id);
    final [newest, estimate] = quotes;
    expect(estimate['expires_at'], isNull);
    expect(newest['valid_until'], isNotNull);
    expect(quoteHasExpired(newest['expires_at'], DateTime.now()), isFalse);
    final operations = BakerOperationsRepository(
      client,
      user,
      accounts['baker']['business'],
    );
    expect(await orders.received(id), 200000);
    expect(await orders.received(accounts['manual']), 0);
    final order = await (await requests(client)).order(id);
    final listed = (await operations.today(
      order.input.date,
    )).orders.singleWhere((row) => row.id == id);
    expect((listed.totalPaisa, listed.receivedPaisa), (580000, 200000));
  });

  test('blocked people, reviews and the support pages load', () async {
    final customer = await signIn('customer'),
        user = customer.auth.currentUser!;
    final own = SafetyRepository(customer, user.id);
    expect(await own.blocked(), isEmpty);
    expect(await own.isOperator(), isFalse);
    await expectLater(
      own.reports(resolved: false),
      throwsA(isA<SafetyFailure>()),
    );
    await CommunicationRepository(customer, user.id).block(accounts['chat']);
    final blocked = (await own.blocked()).single;
    expect(blocked.name, "Bilal's Bakery");
    await own.unblock(blocked.id);
    expect(await own.blocked(), isEmpty);
    final review = await CommunicationRepository(
      customer,
      user.id,
    ).reviewOf(accounts['order']);
    expect((review!.rating, review.hidden), (5, false));

    final operator = await signIn('operator');
    final support = SafetyRepository(operator, operator.auth.currentUser!.id);
    expect(await support.isOperator(), isTrue);
    expect(
      (await support.reports(resolved: false)).last.id,
      accounts['report'],
    );
    final report = await support.details(accounts['report']);
    expect(report.reporter, 'customer');
    expect(report.baker.name, "Ayesha's Bakery");
    expect(report.messages, isNotEmpty);
    expect(report.review!.rating, 5);
  });

  test('an account is exported and deleted with its password', () async {
    final client = await signIn('leaving');
    final user = client.auth.currentUser!;
    final account = AccountRepository(client, user.id);
    final file = jsonDecode(utf8.decode(await account.export()));
    expect(file['email'], accounts['leaving']['email']);
    final overview = await account.deletionOverview();
    expect((overview.available, overview.pending), (true, 0));
    expect(overview.blocking, isEmpty);

    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({
      'requests:local:${user.id}:bakery': 'draft',
      'requests:local:someone-else:bakery': 'draft',
    });
    final preferences = await SharedPreferences.getInstance();
    SupabaseAuthRepository auth(SupabaseClient client) =>
        SupabaseAuthRepository(
          client,
          BackendConfig(
            mode: 'live',
            url: config['SUPABASE_URL'],
            publishableKey: config['SUPABASE_PUBLISHABLE_KEY'],
          ),
          preferences,
        );
    final identity = Identity(user.id, user.email!, verified: true);
    final otherPhone = await signIn('leaving');
    await expectLater(
      auth(client).deleteAccount(identity, 'wrong'),
      throwsA(
        isA<UserFacingFailure>().having(
          (e) => e.key,
          'words',
          'The password is not right.',
        ),
      ),
    );
    expect(client.auth.currentUser!.id, user.id);
    await auth(client).deleteAccount(identity, accounts['leaving']['password']);
    expect(client.auth.currentSession, isNull);
    expect(preferences.getKeys(), {'requests:local:someone-else:bakery'});
    // Trying again after a lost answer, or on another phone, ends the same way.
    await auth(
      otherPhone,
    ).deleteAccount(identity, accounts['leaving']['password']);
    expect(otherPhone.auth.currentSession, isNull);
    await expectLater(signIn('leaving'), throwsA(isA<AuthException>()));
  });

  test('customer opens the bakery by code', () async {
    final client = await signIn('customer');
    final repo = SupabaseDiscoveryRepository(
      client,
      client.auth.currentUser!.id,
    );
    final bakery = await repo.find(accounts['baker']['code']);
    expect(bakery!.name, "Ayesha's Bakery");
    // The second review is from a deleted account: its stars stay.
    expect((bakery.rating, bakery.reviewCount), (4.5, 2));
    final reviews = await repo.reviews(bakery.code);
    expect(
      [for (final r in reviews) (r.rating, r.body)],
      [(4, ''), (5, 'Lovely')],
    );
    expect(await repo.menu(accounts['baker']['code']), isNotEmpty);
  });
}
