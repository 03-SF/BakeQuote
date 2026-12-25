import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/dates.dart';
import '../../auth/application/auth_controller.dart';
import '../application/live_updates.dart';
import '../data/communication_repository.dart';
import '../domain/communication.dart';

String errorText(Object error, String fallback) =>
    error is CommunicationFailure ? error.message : fallback;

/// Opens the conversation of an order for whoever is signed in.
void openChat(
  BuildContext context,
  WidgetRef ref,
  String orderId,
) => context.push(
  '/live/${ref.read(authControllerProvider).profile?.experience}/messages/$orderId',
);

/// The Messages tab.
class MessagesPage extends ConsumerStatefulWidget {
  const MessagesPage({super.key});
  @override
  ConsumerState<MessagesPage> createState() => _MessagesPageState();
}

class _MessagesPageState extends ConsumerState<MessagesPage> {
  List<int?> cursors = [null];

  @override
  Widget build(BuildContext context) {
    // A conversation that moved up between two loads is listed once.
    final shown = <String>{};
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Text('Messages', style: Theme.of(context).textTheme.headlineLarge),
        const SizedBox(height: 12),
        for (final (index, before) in cursors.indexed)
          ...ref
              .watch(conversationsProvider(before))
              .when(
                skipLoadingOnReload: true,
                loading: () => const [LinearProgressIndicator()],
                error: (error, _) => [
                  Text(errorText(error, 'Could not load messages.')),
                  TextButton(
                    onPressed: () =>
                        ref.invalidate(conversationsProvider(before)),
                    child: const Text('Retry'),
                  ),
                ],
                data: (rows) => [
                  if (index == 0 && rows.isEmpty)
                    const Text(
                      'No messages yet. To start a conversation, open an order and choose Messages.',
                    ),
                  for (final row in rows)
                    if (shown.add(row.orderId)) _ConversationCard(row),
                  if (index == cursors.length - 1 &&
                      rows.length == conversationPageSize)
                    TextButton(
                      onPressed: () => setState(
                        () => cursors = [...cursors, rows.last.lastSequence],
                      ),
                      child: const Text('Show more'),
                    ),
                ],
              ),
      ],
    );
  }
}

class _ConversationCard extends ConsumerWidget {
  const _ConversationCard(this.row);
  final Conversation row;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final weight = row.unread > 0 ? FontWeight.w700 : null;
    return Card(
      child: ListTile(
        title: Text(row.otherName, style: TextStyle(fontWeight: weight)),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Order: ${row.product}'),
            Text(
              row.lastText,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontWeight: weight),
            ),
            Text(momentLabel(row.lastAt)),
          ],
        ),
        trailing: row.unread == 0
            ? null
            : Badge(
                label: Text(
                  '${row.unread}',
                  semanticsLabel: '${row.unread} new',
                ),
              ),
        onTap: () => openChat(context, ref, row.orderId),
      ),
    );
  }
}

/// Opens the chat from the order's own page.
class OrderChatButton extends ConsumerWidget {
  const OrderChatButton({required this.orderId, super.key});
  final String orderId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final unread =
        ref.watch(conversationDetailsProvider(orderId)).value?.unread ?? 0;
    return OutlinedButton.icon(
      onPressed: () => openChat(context, ref, orderId),
      icon: const Icon(Icons.chat_bubble_outline),
      label: Text(unread == 0 ? 'Messages' : 'Messages ($unread new)'),
    );
  }
}
