import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/dates.dart';
import '../../auth/application/auth_controller.dart';
import '../data/safety_repository.dart';
import '../domain/safety.dart';

/// Reports waiting for a support operator. The server refuses everyone else.
class ReportsPage extends ConsumerStatefulWidget {
  const ReportsPage({super.key});
  @override
  ConsumerState<ReportsPage> createState() => _ReportsPageState();
}

class _ReportsPageState extends ConsumerState<ReportsPage> {
  bool resolved = false;
  List<int?> cursors = [null];

  void show(bool value) => setState(() {
    resolved = value;
    cursors = [null];
  });

  @override
  Widget build(BuildContext context) {
    final role = ref.watch(authControllerProvider).profile?.experience;
    return Scaffold(
      appBar: AppBar(title: const Text('Reports')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('Waiting'),
                    selected: !resolved,
                    onSelected: (_) => show(false),
                  ),
                  ChoiceChip(
                    label: const Text('Closed'),
                    selected: resolved,
                    onSelected: (_) => show(true),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              for (final (index, before) in cursors.indexed)
                ...ref
                    .watch(
                      reportsProvider((resolved: resolved, before: before)),
                    )
                    .when(
                      loading: () => const [LinearProgressIndicator()],
                      error: (error, _) => [
                        Text(safetyError(error)),
                        TextButton(
                          onPressed: () => ref.invalidate(reportsProvider),
                          child: const Text('Retry'),
                        ),
                      ],
                      data: (rows) => [
                        if (index == 0 && rows.isEmpty)
                          Text(
                            resolved
                                ? 'No closed reports.'
                                : 'No reports are waiting.',
                          ),
                        for (final row in rows)
                          Card(
                            child: ListTile(
                              title: Text(
                                reportReasons[row.reason] ?? row.reason,
                              ),
                              subtitle: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (row.body.isNotEmpty)
                                    Text(
                                      row.body,
                                      maxLines: 3,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  Text(
                                    'From the ${row.reporter} · ${row.reference} · ${momentLabel(row.createdAt)}',
                                  ),
                                ],
                              ),
                              onTap: () =>
                                  context.push('/live/$role/reports/${row.id}'),
                            ),
                          ),
                        if (index == cursors.length - 1 &&
                            rows.length == reportPageSize)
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

class ReportPage extends ConsumerStatefulWidget {
  const ReportPage(this.id, {super.key});
  final String id;
  @override
  ConsumerState<ReportPage> createState() => _ReportPageState();
}

class _ReportPageState extends ConsumerState<ReportPage> {
  String? notice;
  bool busy = false;

  Future<void> act(String action) async {
    final note = await showDialog<String>(
      context: context,
      builder: (context) => _NoteDialog(title: reportActionLabels[action]!),
    );
    if (note == null || !mounted) return;
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      await ref.read(safetyRepositoryProvider).act(widget.id, action, note);
      if (!mounted) return;
      ref.invalidate(reportDetailsProvider(widget.id));
      ref.invalidate(reportsProvider);
      setState(() => notice = 'Done: ${reportActionLabels[action]}.');
    } catch (error) {
      if (mounted) setState(() => notice = safetyError(error));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Report')),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ref
            .watch(reportDetailsProvider(widget.id))
            .when(
              skipLoadingOnRefresh: true,
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(safetyError(error)),
                    TextButton(
                      onPressed: () =>
                          ref.invalidate(reportDetailsProvider(widget.id)),
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
              data: (report) => _details(context, report),
            ),
      ),
    ),
  );

  Widget _details(BuildContext context, ReportDetails report) {
    final title = Theme.of(context).textTheme.titleLarge;
    String who(String side) =>
        side == 'customer' ? report.customer.name : report.baker.name;
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Text(
          reportReasons[report.reason] ?? report.reason,
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        Text(
          '${report.resolved ? 'Closed' : 'Waiting'} · ${momentLabel(report.createdAt)}',
        ),
        const SizedBox(height: 12),
        Text(report.body),
        const SizedBox(height: 12),
        Text('Reported by the ${report.reporter}, ${who(report.reporter)}'),
        Text(
          'Order ${report.reference}: ${report.productName} (${report.orderStatus})',
        ),
        for (final (label, party) in [
          ('Customer', report.customer),
          ('Baker', report.baker),
        ])
          Text('$label: ${party.name}${party.suspended ? ' (suspended)' : ''}'),
        if (report.review case final review?) ...[
          const SizedBox(height: 16),
          Text('Review', style: title),
          Text(
            '${review.rating} out of 5${review.hidden ? ' (hidden)' : ''}${review.body.isEmpty ? '' : '\n${review.body}'}',
          ),
        ],
        const SizedBox(height: 16),
        Text('Messages', style: title),
        if (report.messages.isEmpty) const Text('No messages in this order.'),
        for (final message in report.messages)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '${who(message.from)}, ${momentLabel(message.at)}\n${[if (message.body.isNotEmpty) message.body, if (message.photos > 0) '[${message.photos} photo${message.photos == 1 ? '' : 's'}]'].join(' ')}',
            ),
          ),
        const SizedBox(height: 16),
        Text('What to do', style: title),
        const Text(
          'A suspended person cannot send messages or have new requests, and a suspended bakery cannot be found. Current orders continue.',
        ),
        const SizedBox(height: 8),
        if (notice != null) Semantics(liveRegion: true, child: Text(notice!)),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final action in availableActions(report))
              action == 'resolve'
                  ? FilledButton(
                      onPressed: busy ? null : () => act(action),
                      child: Text(reportActionLabels[action]!),
                    )
                  : OutlinedButton(
                      onPressed: busy ? null : () => act(action),
                      child: Text(reportActionLabels[action]!),
                    ),
          ],
        ),
        if (report.actions.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text('Done so far', style: title),
          for (final done in report.actions)
            Text(
              '${momentLabel(done.at)}: ${reportActionLabels[done.action] ?? done.action}. ${done.note}',
            ),
        ],
      ],
    );
  }
}

class _NoteDialog extends StatefulWidget {
  const _NoteDialog({required this.title});
  final String title;
  @override
  State<_NoteDialog> createState() => _NoteDialogState();
}

class _NoteDialogState extends State<_NoteDialog> {
  final note = TextEditingController();

  @override
  void dispose() {
    note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('${widget.title}?'),
    scrollable: true,
    content: TextField(
      controller: note,
      minLines: 2,
      maxLines: 4,
      maxLength: 1000,
      onChanged: (_) => setState(() {}),
      decoration: const InputDecoration(
        labelText: 'Why? Only support sees this.',
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: note.text.trim().isEmpty
            ? null
            : () => Navigator.pop(context, note.text),
        child: Text(widget.title),
      ),
    ],
  );
}
