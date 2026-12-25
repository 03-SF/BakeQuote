import 'dart:typed_data';
import 'package:bakequote_mobile/core/live_changes.dart';
import 'package:bakequote_mobile/features/auth/application/auth_controller.dart';
import 'package:bakequote_mobile/features/auth/domain/auth_models.dart';
import 'package:bakequote_mobile/features/communication/application/live_updates.dart';
import 'package:bakequote_mobile/features/communication/data/communication_repository.dart';
import 'package:bakequote_mobile/features/communication/domain/communication.dart';
import 'package:bakequote_mobile/features/communication/presentation/chat_page.dart';
import 'package:bakequote_mobile/features/communication/presentation/messages_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class Me extends AuthController {
  @override
  AuthViewState build() => const AuthViewState(
    phase: AuthPhase.signedIn,
    identity: Identity('me', 'me@example.test', verified: true),
  );
}

OrderMessage message(int sequence, {String from = 'them', String? body}) =>
    OrderMessage(
      id: 'm$sequence',
      senderId: from,
      body: body ?? 'Message $sequence',
      sequence: sequence,
      createdAt: '2026-12-25T10:00:00Z',
    );

class FakeChat implements CommunicationRepository {
  FakeChat(this.stored);
  final List<OrderMessage> stored;
  final sentIds = <String>[], readUpTo = <int>[];
  bool loseReply = false, canSend = true;
  int ids = 0;

  @override
  String newMessageId() => 'id-${ids++}';

  @override
  Future<List<OrderMessage>> messages(
    String orderId, {
    int? before,
    int? after,
  }) async {
    final match = stored
        .where((m) => before == null || m.sequence < before)
        .where((m) => after == null || m.sequence > after)
        .toList();
    return after != null
        ? match.take(messagePageSize).toList()
        : match.skip(match.length > 50 ? match.length - 50 : 0).toList();
  }

  @override
  Future<void> send(
    String orderId, {
    required String messageId,
    required String body,
    List<String> photos = const [],
  }) async {
    if (!sentIds.contains(messageId)) {
      stored.add(message(stored.length + 1, from: 'me', body: body));
    }
    sentIds.add(messageId);
    if (loseReply) throw StateError('Connection lost');
  }

  @override
  Future<void> markRead(String orderId, int sequence) async =>
      readUpTo.add(sequence);

  @override
  Future<ConversationDetails> details(String orderId) async =>
      ConversationDetails(
        otherName: "Ayesha's Bakery",
        product: 'Cake',
        reference: 'BQ-1',
        status: 'pending',
        canSend: canSend,
        blockedByMe: false,
        unread: 0,
      );

  @override
  Future<List<Conversation>> conversations({int? before}) async => [
    const Conversation(
      orderId: 'order',
      otherName: "Ayesha's Bakery",
      product: 'Cake',
      status: 'pending',
      lastSequence: 9,
      lastText: 'You: Photo',
      lastAt: '2026-12-25T10:00:00Z',
      unread: 3,
    ),
  ];

  @override
  Future<UnreadCounts> unread() async => (messages: 0, notifications: 0);

  @override
  Future<String> uploadPhoto(String orderId, Uint8List bytes) async => 'path';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<ProviderContainer> pump(
  WidgetTester tester,
  FakeChat chat,
  Widget page, {
  double text = 1,
}) async {
  tester.view.physicalSize = const Size(320, 640);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = text;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final container = ProviderContainer(
    overrides: [
      authControllerProvider.overrideWith(Me.new),
      communicationRepositoryProvider.overrideWith((ref) async => chat),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(home: page),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  test('Previews describe photos and own messages', () {
    expect(messagePreview('Hi', 0, mine: true), 'You: Hi');
    expect(messagePreview('', 1, mine: false), 'Photo');
    expect(messagePreview('', 2, mine: true), 'You: 2 photos');
  });

  testWidgets('A new message appears by itself and is marked as read', (
    tester,
  ) async {
    final chat = FakeChat([message(1)]);
    final container = await pump(tester, chat, const ChatPage('order'));
    expect(find.text('Message 1'), findsOneWidget);
    expect(chat.readUpTo, [1]);
    chat.stored.add(message(2, body: 'It is ready'));
    container.read(liveChangesProvider.notifier).message('another order');
    await tester.pumpAndSettle();
    expect(find.text('It is ready'), findsNothing);
    container.read(liveChangesProvider.notifier).message('order');
    await tester.pumpAndSettle();
    expect(find.text('It is ready'), findsOneWidget);
    expect(chat.readUpTo, [1, 2]);
  });

  testWidgets('A message whose reply was lost is not sent twice', (
    tester,
  ) async {
    final chat = FakeChat([])..loseReply = true;
    await pump(tester, chat, const ChatPage('order'));
    expect(find.textContaining('No messages yet'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Hello');
    await tester.tap(find.byTooltip('Send message'));
    await tester.pumpAndSettle();
    expect(find.text('Could not send. Retry.'), findsOneWidget);
    chat.loseReply = false;
    await tester.tap(find.byTooltip('Send message'));
    await tester.pumpAndSettle();
    expect(chat.sentIds, ['id-0', 'id-0']);
    expect(find.text('Hello'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Hello');
    await tester.tap(find.byTooltip('Send message'));
    await tester.pumpAndSettle();
    expect(chat.sentIds.last, 'id-1');
    expect(find.text('Hello'), findsNWidgets(2));
  });

  testWidgets('Earlier messages load without gaps while new ones arrive', (
    tester,
  ) async {
    final chat = FakeChat([for (var n = 1; n <= 120; n++) message(n)]);
    final container = await pump(tester, chat, const ChatPage('order'));
    List<int> loaded() => [
      for (final m
          in container.read(chatProvider('order')).requireValue.messages)
        m.sequence,
    ];
    expect(loaded(), [for (var n = 71; n <= 120; n++) n]);
    for (var n = 121; n <= 190; n++) {
      chat.stored.add(message(n));
    }
    final controller = container.read(chatProvider('order').notifier);
    await Future.wait([controller.loadEarlier(), controller.loadNew()]);
    await controller.loadEarlier();
    expect(loaded(), [for (var n = 1; n <= 190; n++) n]);
    expect(
      container.read(chatProvider('order')).requireValue.hasEarlier,
      isFalse,
    );
    await tester.pumpAndSettle();
  });

  testWidgets('A closed conversation can be read but not answered', (
    tester,
  ) async {
    final chat = FakeChat([message(1)])..canSend = false;
    await pump(tester, chat, const ChatPage('order'), text: 2);
    expect(find.text('Message 1'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('This conversation is closed'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('The Messages tab shows who wrote and what is unread', (
    tester,
  ) async {
    await pump(
      tester,
      FakeChat([]),
      const Scaffold(body: MessagesPage()),
      text: 2,
    );
    expect(find.text("Ayesha's Bakery"), findsOneWidget);
    expect(find.text('You: Photo'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
