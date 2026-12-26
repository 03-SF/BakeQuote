import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/dates.dart';
import '../../auth/application/auth_controller.dart';
import '../application/live_updates.dart';
import '../application/push.dart';
import '../data/communication_repository.dart';
import '../domain/communication.dart';
import 'messages_page.dart' show errorText;

IconData _icon(String kind) => switch (kind) {
  'requested' => Icons.inbox_outlined,
  'quote_revised' || 'quote_agreed' => Icons.sell_outlined,
  'rescheduled' => Icons.event_outlined,
  'cancellation_requested' ||
  'cancelled' ||
  'cancellation_rejected' ||
  'status_declined' ||
  'status_withdrawn' => Icons.event_busy_outlined,
  'reviewed' => Icons.star_outline,
  'report' || 'report_resolved' => Icons.flag_outlined,
  'account' || 'account_deleted' => Icons.info_outline,
  _ => Icons.cake_outlined,
};

class NotificationsPage extends ConsumerStatefulWidget {
  const NotificationsPage({super.key});
  @override
  ConsumerState<NotificationsPage> createState() => _NotificationsPageState();
}

class _NotificationsPageState extends ConsumerState<NotificationsPage> {
  List<int?> cursors = [null];
  String? notice;

  Future<void> markAll() async {
    try {
      await (await ref.read(
        communicationRepositoryProvider.future,
      )).markNotificationsRead();
      ref.invalidate(notificationsProvider);
      ref.invalidate(unreadProvider);
    } catch (error) {
      if (mounted) {
        setState(() => notice = errorText(error, 'Could not update. Retry.'));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final role = ref.watch(authControllerProvider).profile?.experience;
    final unread = ref.watch(unreadProvider).value?.notifications ?? 0;
    final shown = <String>{};
    return Scaffold(
      appBar: AppBar(title: const Text('Notifications')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              const PushPrompt(),
              if (unread > 0)
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TextButton(
                    onPressed: markAll,
                    child: const Text('Mark all as read'),
                  ),
                ),
              if (notice != null)
                Semantics(liveRegion: true, child: Text(notice!)),
              for (final (index, before) in cursors.indexed)
                ...ref
                    .watch(notificationsProvider(before))
                    .when(
                      skipLoadingOnReload: true,
                      loading: () => const [LinearProgressIndicator()],
                      error: (error, _) => [
                        Text(errorText(error, 'Could not load notifications.')),
                        TextButton(
                          onPressed: () =>
                              ref.invalidate(notificationsProvider(before)),
                          child: const Text('Retry'),
                        ),
                      ],
                      data: (rows) => [
                        if (index == 0 && rows.isEmpty)
                          const Text(
                            'Nothing yet. Changes to your orders appear here.',
                          ),
                        for (final row in rows)
                          if (shown.add(row.id))
                            Card(
                              child: ListTile(
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                horizontalTitleGap: 12,
                                leading: Icon(_icon(row.kind)),
                                title: Text(
                                  row.body,
                                  semanticsLabel: row.read
                                      ? row.body
                                      : 'Unread. ${row.body}',
                                  style: TextStyle(
                                    fontWeight: row.read
                                        ? null
                                        : FontWeight.w700,
                                  ),
                                ),
                                subtitle: Text(momentLabel(row.createdAt)),
                                onTap: switch (row) {
                                  OrderNotification(kind: 'report') =>
                                    () => context.push('/live/$role/reports'),
                                  OrderNotification(orderId: '') => null,
                                  _ => () => context.push(
                                    '/live/$role/requests/${row.orderId}',
                                  ),
                                },
                              ),
                            ),
                        if (index == cursors.length - 1 &&
                            rows.length == notificationPageSize)
                          TextButton(
                            onPressed: () => setState(
                              () => cursors = [...cursors, rows.last.sequence],
                            ),
                            child: const Text('Show more'),
                          ),
                      ],
                    ),
            ],
          ),
        ),
      ),
    );
  }
}
