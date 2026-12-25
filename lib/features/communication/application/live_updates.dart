import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide AuthState;
import '../../../core/config/backend_config.dart';
import '../../../core/live_changes.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_models.dart';
import '../data/communication_repository.dart';
import '../domain/communication.dart';

/// Keeps one live connection while someone is signed in. The server only sends
/// rows the listener may read. If the connection drops, the app asks every 30
/// seconds instead, and once more when it returns, so nothing is missed.
final liveUpdatesProvider = Provider.autoDispose<void>((ref) {
  if (ref.watch(backendConfigProvider).isPreview) return;
  final userId = ref.watch(
    authControllerProvider.select(
      (s) => s.phase == AuthPhase.signedIn ? s.identity?.id : null,
    ),
  );
  if (userId == null) return;
  final client = ref.watch(supabaseClientProvider);
  void tell(void Function(LiveChanges) change) {
    if (ref.mounted) change(ref.read(liveChangesProvider.notifier));
  }

  void everything() => tell((changes) => changes.everything());

  var connected = false;
  final channel = client
      .channel('live:$userId')
      .onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'order_messages',
        callback: (event) => tell(
          (changes) => changes.message(event.newRecord['order_id'] as String?),
        ),
      )
      .onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'notifications',
        callback: (event) {
          // Messages already arrive through their own table.
          if (event.newRecord['kind'] == 'message') return;
          tell(
            (changes) => changes.order(event.newRecord['order_id'] as String?),
          );
        },
      )
      // "Subscribed" comes before the server listens to the database. Only this
      // event means that nothing sent from now on is missed.
      .onSystemEvents((event) {
        if (event is Map &&
            event['extension'] == 'postgres_changes' &&
            event['status'] == 'ok') {
          connected = true;
          everything();
        }
      })
      .subscribe((status, _) {
        if (status != RealtimeSubscribeStatus.subscribed) connected = false;
      });
  final fallback = Timer.periodic(const Duration(seconds: 30), (_) {
    if (!connected) everything();
  });
  final lifecycle = AppLifecycleListener(onResume: everything);
  ref.onDispose(() {
    fallback.cancel();
    lifecycle.dispose();
    unawaited(client.removeChannel(channel));
  });
});

final unreadProvider = FutureProvider.autoDispose<UnreadCounts>((ref) async {
  ref.watch(liveChangesProvider);
  return (await ref.watch(communicationRepositoryProvider.future)).unread();
}, retry: (_, _) => null);

/// One page of the Messages tab, older than the given sequence.
final conversationsProvider = FutureProvider.autoDispose
    .family<List<Conversation>, int?>((ref, before) async {
      ref.watch(liveChangesProvider.select((c) => c.messages));
      return (await ref.watch(
        communicationRepositoryProvider.future,
      )).conversations(before: before);
    }, retry: (_, _) => null);

final conversationDetailsProvider = FutureProvider.autoDispose
    .family<ConversationDetails, String>((ref, orderId) async {
      ref.watch(liveChangesProvider);
      return (await ref.watch(
        communicationRepositoryProvider.future,
      )).details(orderId);
    }, retry: (_, _) => null);

typedef ChatMessages = ({List<OrderMessage> messages, bool hasEarlier});

/// The loaded part of one conversation. New messages are added to it, so
/// reading older ones is never interrupted.
class ChatController extends AsyncNotifier<ChatMessages> {
  ChatController(this.orderId);
  final String orderId;
  Future<void> _queue = Future.value();

  @override
  Future<ChatMessages> build() async {
    final repository = await ref.watch(communicationRepositoryProvider.future);
    ref.listen(liveChangesProvider, (before, change) {
      if (change.messages != before?.messages &&
          (change.orderId == null || change.orderId == orderId)) {
        unawaited(loadNew().catchError((_) {}));
      }
    });
    final messages = await repository.messages(orderId);
    return (messages: messages, hasEarlier: messages.length == messagePageSize);
  }

  Future<void> loadNew() => _change((repository, now) async {
    var messages = now.messages;
    while (true) {
      final more = await repository.messages(
        orderId,
        after: messages.isEmpty ? 0 : messages.last.sequence,
      );
      messages = mergeMessages(messages, more);
      if (more.length < messagePageSize) break;
    }
    return (messages: messages, hasEarlier: now.hasEarlier);
  });

  Future<void> loadEarlier() => _change((repository, now) async {
    final more = await repository.messages(
      orderId,
      before: now.messages.first.sequence,
    );
    return (
      messages: mergeMessages(more, now.messages),
      hasEarlier: more.length == messagePageSize,
    );
  });

  /// One at a time, so two loads cannot overwrite each other.
  Future<void> _change(
    Future<ChatMessages> Function(CommunicationRepository, ChatMessages) load,
  ) {
    final next = _queue.catchError((_) {}).then((_) async {
      if (!ref.mounted || !state.hasValue) return;
      final repository = await ref.read(communicationRepositoryProvider.future);
      final result = await load(repository, state.requireValue);
      if (ref.mounted) state = AsyncData(result);
    });
    _queue = next;
    return next;
  }
}

final chatProvider = AsyncNotifierProvider.autoDispose
    .family<ChatController, ChatMessages, String>(
      ChatController.new,
      retry: (_, _) => null,
    );

/// One page of order updates, older than the given sequence.
final notificationsProvider = FutureProvider.autoDispose
    .family<List<OrderNotification>, int?>((ref, before) async {
      ref.watch(liveChangesProvider.select((c) => c.orders));
      return (await ref.watch(
        communicationRepositoryProvider.future,
      )).notifications(before: before);
    }, retry: (_, _) => null);

final orderReviewProvider = FutureProvider.autoDispose
    .family<OrderReview?, String>(
      (ref, orderId) async => (await ref.watch(
        communicationRepositoryProvider.future,
      )).reviewOf(orderId),
      retry: (_, _) => null,
    );
