import 'dart:async';
import 'package:bakequote_mobile/features/auth/application/auth_controller.dart';
import 'package:bakequote_mobile/features/auth/domain/auth_models.dart';
import 'package:bakequote_mobile/features/communication/application/push.dart';
import 'package:bakequote_mobile/features/communication/data/communication_repository.dart';
import 'package:bakequote_mobile/features/communication/domain/communication.dart';
import 'package:bakequote_mobile/features/communication/presentation/notifications_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class Session extends AuthController {
  @override
  AuthViewState build() => const AuthViewState(
    phase: AuthPhase.signedIn,
    identity: Identity('me', 'me@example.test', verified: true),
  );
  void leave() => state = const AuthViewState(phase: AuthPhase.signedOut);
}

class FakeUpdates implements CommunicationRepository {
  FakeUpdates(this.total);
  final int total;
  bool read = false;
  final devices = <(String, String)>[];

  @override
  Future<List<OrderNotification>> notifications({int? before}) async => [
    for (
      var n = (before ?? total + 1) - 1;
      n > 0 && n > (before ?? total + 1) - 1 - notificationPageSize;
      n--
    )
      OrderNotification(
        id: 'n$n',
        orderId: 'order$n',
        kind: 'confirmed',
        body: 'Update $n',
        createdAt: '2026-12-25T10:00:00Z',
        read: read,
        sequence: n,
      ),
  ];

  @override
  Future<UnreadCounts> unread() async =>
      (messages: 0, notifications: read ? 0 : total);

  @override
  Future<void> markNotificationsRead([String? orderId]) async => read = true;

  @override
  Future<void> registerDevice(String token, String platform) async =>
      devices.add((token, platform));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakePush implements PushMessaging {
  FakePush({required this.granted});
  bool granted;
  int left = 0;
  final _addresses = StreamController<String>.broadcast();

  @override
  String get platform => 'android';
  @override
  Future<bool> allowed() async => granted;
  @override
  Future<bool> ask() async => granted = true;
  @override
  Stream<String> get addresses => _addresses.stream;
  @override
  Future<void> register() async => _addresses.add('phone-1');
  @override
  Future<void> unregister() async => left++;
  @override
  Stream<PushTap> get taps => const Stream.empty();
}

void main() {
  late ProviderContainer container;

  Future<void> show(
    WidgetTester tester,
    FakeUpdates updates, {
    FakePush? push,
  }) async {
    container = ProviderContainer(
      overrides: [
        authControllerProvider.overrideWith(Session.new),
        communicationRepositoryProvider.overrideWith((ref) async => updates),
        pushMessagingProvider.overrideWith((ref) async => push),
      ],
    );
    addTearDown(container.dispose);
    container.listen(pushRegistrationProvider, (_, _) {});
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: NotificationsPage()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('lists updates, older ones on request, and marks them read', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final updates = FakeUpdates(notificationPageSize + 2);
    await show(tester, updates);
    expect(find.bySemanticsLabel(RegExp('Unread. Update 32')), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Show more'), 400);
    await tester.tap(find.text('Show more'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Update 1'), 400);
    expect(find.text('Show more'), findsNothing);

    await tester.scrollUntilVisible(find.text('Mark all as read'), -400);
    await tester.tap(find.text('Mark all as read'));
    await tester.pumpAndSettle();
    expect(find.text('Mark all as read'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('Unread')), findsNothing);
    semantics.dispose();
  });

  testWidgets('says so when there is nothing, and offers no push without it', (
    tester,
  ) async {
    await show(tester, FakeUpdates(0));
    expect(find.textContaining('Nothing yet'), findsOneWidget);
    expect(find.text('Turn on'), findsNothing);
  });

  testWidgets('push starts only when turned on and stops at sign-out', (
    tester,
  ) async {
    final updates = FakeUpdates(0), push = FakePush(granted: false);
    await show(tester, updates, push: push);
    expect(updates.devices, isEmpty);
    await tester.tap(find.text('Turn on'));
    await tester.pumpAndSettle();
    expect(updates.devices, [('phone-1', 'android')]);
    expect(find.text('Turn on'), findsNothing);
    (container.read(authControllerProvider.notifier) as Session).leave();
    await tester.pumpAndSettle();
    expect(push.left, 1);
  });
}
