// Runs the app's own repositories against the local Supabase stack, using the
// accounts created by scripts/verify_journey.py. Not part of `flutter test`:
//
//   python3 scripts/verify_journey.py --accounts-file build/accounts.json
//   BQ_ACCOUNTS=build/accounts.json flutter test test_live
import 'dart:convert';
import 'dart:io';
import 'package:bakequote_mobile/features/baker/data/baker_operations_repository.dart';
import 'package:bakequote_mobile/features/communication/data/communication_repository.dart';
import 'package:bakequote_mobile/features/discovery/data/discovery_repository.dart';
import 'package:bakequote_mobile/features/orders/data/order_repository.dart';
import 'package:bakequote_mobile/features/requests/data/request_repository.dart';
import 'package:bakequote_mobile/features/requests/domain/request.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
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

  Future<List<RequestRecord>> everyOrder(RequestRepository repo) async {
    final all = <RequestRecord>[];
    while (true) {
      final page = await repo.orders(after: all.isEmpty ? null : all.last.id);
      all.addAll(page);
      if (page.length < 20) return all;
    }
  }

  test('customer lists and opens every order', () async {
    final repo = await requests(await signIn('customer'));
    final all = await everyOrder(repo);
    expect(all.length, greaterThan(10));
    expect(all.map((o) => o.id).toSet().length, all.length);
    for (final order in all) {
      expect((await repo.order(order.id)).reference, order.reference);
    }
  });

  test('baker lists orders when one of them is a manual order', () async {
    final repo = await requests(await signIn('baker'));
    final all = await everyOrder(repo);
    expect(all.map((o) => o.id), contains(accounts['manual']));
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
    expect((await operations.contacts()).single.name, 'Walk-in');
    final chat = CommunicationRepository(client, user);
    expect(await chat.notifications(), isNotEmpty);
  });

  test('customer opens the bakery by code', () async {
    final client = await signIn('customer');
    final repo = SupabaseDiscoveryRepository(
      client,
      client.auth.currentUser!.id,
    );
    final bakery = await repo.find(accounts['baker']['code']);
    expect(bakery!.name, "Ayesha's Bakery");
    expect(await repo.menu(accounts['baker']['code']), isNotEmpty);
  });
}
