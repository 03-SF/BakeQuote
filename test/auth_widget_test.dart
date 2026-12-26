import 'dart:async';
import 'package:bakequote_mobile/core/config/backend_config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bakequote_mobile/app/app.dart';
import 'package:bakequote_mobile/features/auth/application/auth_controller.dart';
import 'package:bakequote_mobile/features/auth/presentation/auth_pages.dart';
import 'package:bakequote_mobile/features/communication/application/live_updates.dart';
import 'package:bakequote_mobile/features/discovery/application/discovery_controller.dart';
import 'package:bakequote_mobile/features/discovery/domain/discovery.dart';
import 'support/fake_auth_repository.dart';

class FakeBakeries implements DiscoveryRepository {
  final asked = <String>[];
  @override
  Future<Bakery?> find(String code) async {
    asked.add(code);
    return Bakery(
      id: code,
      code: code,
      name: 'Bakery $code',
      description: '',
      location: '',
      minimum: 0,
      pickup: true,
      delivery: false,
    );
  }

  @override
  Future<List<MenuProduct>> menu(String code, {String? after}) async => [];
  @override
  Future<List<BakeryReview>> reviews(String code, {int? before}) async => [];
  @override
  Future<List<SavedBakery>> recent() async => [];
  @override
  Future<List<SavedBakery>> saved({String? after}) async => [];
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<bool>.value(false);
}

void main() {
  testWidgets('Onboarding requires an explicit initial experience', (
    tester,
  ) async {
    final repo = FakeAuthRepository();
    final container = authContainer(repo);
    addTearDown(container.dispose);
    addTearDown(repo.events.close);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: IdentityPage()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, 'Ayesha');
    await tester.ensureVisible(find.widgetWithText(FilledButton, 'Continue'));
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Choose Customer or Baker'), findsOneWidget);
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Baker').last);
    await tester.pumpAndSettle();
    expect(find.text('Business name'), findsOneWidget);
    expect(find.text('Choose Customer or Baker'), findsNothing);
  });
  testWidgets(
    'Missing live configuration becomes an error rather than endless loading',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          backendConfigProvider.overrideWithValue(
            const BackendConfig(mode: 'live'),
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const BakeQuoteApp(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Account unavailable'), findsOneWidget);
      expect(
        find.textContaining('Live backend setup is missing.'),
        findsOneWidget,
      );
      expect(find.textContaining('--dart-define-from-file='), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    },
  );
  testWidgets('A shared bakery link opens the bakery, also a second one', (
    tester,
  ) async {
    const one = 'ABCDEF0123456789ABCDEF0123456789',
        two = '00000000000000000000000000000002';
    final repo = FakeAuthRepository()..restored = alice;
    final links = StreamController<Uri>.broadcast();
    final bakeries = FakeBakeries();
    final container = ProviderContainer(
      overrides: [
        backendConfigProvider.overrideWithValue(testLiveConfig),
        authRepositoryProvider.overrideWith((ref) async => repo),
        incomingAuthLinksProvider.overrideWithValue(links.stream),
        initialAuthLinkProvider.overrideWithValue(
          Future.value(Uri.parse('dev.bakequote.mobile://bakery/$one')),
        ),
        discoveryRepositoryProvider.overrideWithValue(bakeries),
        liveUpdatesProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(links.close);
    addTearDown(repo.events.close);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const BakeQuoteApp(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Bakery $one'), findsOneWidget);
    links.add(Uri.parse('dev.bakequote.mobile://bakery/$two'));
    await tester.pumpAndSettle();
    expect(find.text('Bakery $two'), findsOneWidget);
    links.add(Uri.parse('dev.bakequote.mobile://elsewhere/$one'));
    await tester.pumpAndSettle();
    expect(bakeries.asked, [one, two]);
  });
  testWidgets(
    'Live login validates, loads real identity and protects role routes',
    (tester) async {
      final repo = FakeAuthRepository();
      final c = authContainer(repo);
      addTearDown(c.dispose);
      addTearDown(repo.events.close);
      await tester.pumpWidget(
        UncontrolledProviderScope(container: c, child: const BakeQuoteApp()),
      );
      await tester.pumpAndSettle();
      expect(find.text('Sign in'), findsWidgets);
      c.read(routerProvider).go('/bakery/ABCDEF0123456789ABCDEF0123456789');
      await tester.pumpAndSettle();
      expect(find.text('Explore customer preview'), findsNothing);
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a valid email'), findsOneWidget);
      expect(repo.logins, 0);
      await tester.enterText(
        find.byType(TextFormField).at(0),
        'alice@example.test',
      );
      await tester.enterText(find.byType(TextFormField).at(1), 'password');
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await tester.pumpAndSettle();
      expect(find.text('Find a bakery'), findsOneWidget);
      expect(
        c
            .read(routerProvider)
            .routeInformationProvider
            .value
            .uri
            .queryParameters['bakery'],
        'ABCDEF0123456789ABCDEF0123456789',
      );
      expect(
        c.read(authControllerProvider).identity?.email,
        'alice@example.test',
      );
      expect(find.text('Sara Ahmed'), findsNothing);
      c.read(routerProvider).go('/live/baker/today');
      await tester.pumpAndSettle();
      expect(
        c.read(routerProvider).routeInformationProvider.value.uri.path,
        '/live/customer/home',
      );
      await tester.tap(find.byTooltip('Log out'));
      await tester.pumpAndSettle();
      expect(find.text('alice@example.test'), findsNothing);
      expect(c.read(authControllerProvider).profile, isNull);
    },
  );
  for (final known in [true, false]) {
    testWidgets(
      known
          ? 'Registering needs the terms, which open in the browser'
          : 'Without published terms nobody is asked to agree',
      (tester) async {
        final repo = FakeAuthRepository();
        final container = ProviderContainer(
          overrides: [
            backendConfigProvider.overrideWithValue(
              BackendConfig(
                mode: 'live',
                url: testLiveConfig.url,
                publishableKey: testLiveConfig.publishableKey,
                termsUrl: known ? 'https://example.invalid/terms' : '',
                privacyUrl: known ? 'https://example.invalid/privacy' : '',
              ),
            ),
            authRepositoryProvider.overrideWith((ref) async => repo),
            incomingAuthLinksProvider.overrideWithValue(const Stream.empty()),
            initialAuthLinkProvider.overrideWithValue(Future.value(null)),
          ],
        );
        addTearDown(container.dispose);
        addTearDown(repo.events.close);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const BakeQuoteApp(),
          ),
        );
        await tester.pumpAndSettle();
        container.read(routerProvider).go('/auth/register');
        await tester.pumpAndSettle();
        for (final (index, text) in [
          'Ayesha',
          'new@example.test',
          'password',
          'password',
        ].indexed) {
          await tester.enterText(find.byType(TextFormField).at(index), text);
        }
        final create = find.widgetWithText(FilledButton, 'Create account');
        final terms = find.textContaining('I agree to the terms');
        await tester.ensureVisible(create);
        await tester.tap(create);
        await tester.pumpAndSettle();
        expect(terms, known ? findsOneWidget : findsNothing);
        expect(repo.registrations, known ? 0 : 1);
        if (!known) return;
        expect(find.textContaining('Agree to the terms'), findsOneWidget);
        expect(find.text('Privacy policy'), findsOneWidget);
        await tester.tap(terms);
        await tester.pumpAndSettle();
        await tester.ensureVisible(create);
        await tester.tap(create);
        await tester.pumpAndSettle();
        expect(repo.registrations, 1);
      },
    );
  }
  testWidgets(
    'Live English registration validates at narrow width and 160% scale',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final repo = FakeAuthRepository();
      final container = authContainer(repo);
      addTearDown(container.dispose);
      addTearDown(repo.events.close);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const BakeQuoteApp(),
        ),
      );
      await tester.pumpAndSettle();
      container.read(routerProvider).go('/auth/register');
      await tester.pumpAndSettle();
      expect(
        Directionality.of(tester.element(find.byType(Form))),
        TextDirection.ltr,
      );
      await tester.enterText(find.byType(TextFormField).at(0), 'Ayesha');
      await tester.enterText(
        find.byType(TextFormField).at(1),
        'new@example.test',
      );
      await tester.enterText(find.byType(TextFormField).at(2), 'password');
      await tester.enterText(find.byType(TextFormField).at(3), 'different');
      await tester.ensureVisible(
        find.widgetWithText(FilledButton, 'Create account'),
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
      await tester.pumpAndSettle();
      expect(find.text('Passwords do not match'), findsOneWidget);
      expect(repo.registrations, 0);
      expect(tester.takeException(), isNull);
    },
  );
}
