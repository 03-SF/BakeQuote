import 'package:bakequote_mobile/features/baker/data/baker_operations_repository.dart';
import 'package:bakequote_mobile/features/baker/domain/baker_operations.dart';
import 'package:bakequote_mobile/features/baker/presentation/baker_operations_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

Future<void> pumpToday(
  WidgetTester tester, {
  required String timezone,
  required bool active,
}) async {
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => const Scaffold(body: BakerTodayPage()),
      ),
      GoRoute(
        path: '/live/baker/setup',
        builder: (_, _) => const Text('Setup page'),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        bakerTodayProvider.overrideWith(
          (ref, date) async => BakerDay(
            date: '2026-12-25',
            timezone: timezone,
            pending: 0,
            orders: const [],
            active: active,
          ),
        ),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('A new baker is sent to setup from the first page', (
    tester,
  ) async {
    await pumpToday(tester, timezone: '', active: false);
    expect(find.textContaining('Customers cannot order yet'), findsOneWidget);
    expect(find.text('Set availability'), findsOneWidget);
    await tester.tap(find.text('Open baker setup'));
    await tester.pumpAndSettle();
    expect(find.text('Setup page'), findsOneWidget);
  });

  testWidgets('Availability alone does not hide the setup prompt', (
    tester,
  ) async {
    await pumpToday(tester, timezone: 'Asia/Karachi', active: false);
    expect(find.textContaining('Customers cannot order yet'), findsOneWidget);
  });

  testWidgets('A configured baker sees the day and no setup prompt', (
    tester,
  ) async {
    await pumpToday(tester, timezone: 'Asia/Karachi', active: true);
    expect(find.text('Fri 25 Dec 2026 · Asia/Karachi'), findsOneWidget);
    expect(find.text('No confirmed production for this date.'), findsOneWidget);
    expect(find.text('Open baker setup'), findsNothing);
  });
}
