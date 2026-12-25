import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/safety_repository.dart';
import '../domain/safety.dart';

/// Returns true once the report has reached the server.
Future<bool> showReportDialog(BuildContext context, String orderId) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => ReportDialog(orderId: orderId),
    ) ??
    false;

class ReportDialog extends ConsumerStatefulWidget {
  const ReportDialog({required this.orderId, super.key});
  final String orderId;
  @override
  ConsumerState<ReportDialog> createState() => _ReportDialogState();
}

class _ReportDialogState extends ConsumerState<ReportDialog> {
  final details = TextEditingController();
  String? reason;
  String? notice;
  bool busy = false;

  @override
  void dispose() {
    details.dispose();
    super.dispose();
  }

  Future<void> send() async {
    if (reason == null || details.text.trim().isEmpty) {
      setState(() => notice = 'Choose a reason and say what happened.');
      return;
    }
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      await ref
          .read(safetyRepositoryProvider)
          .report(widget.orderId, reason!, details.text);
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          busy = false;
          notice = safetyError(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Keeps the page's connection alive while the dialog is open.
    ref.watch(safetyRepositoryProvider);
    return AlertDialog(
      title: const Text('Report a problem'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Our support team will read this and the messages in this order. The other person is not told.',
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            initialValue: reason,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Reason'),
            items: [
              for (final entry in reportReasons.entries)
                DropdownMenuItem(value: entry.key, child: Text(entry.value)),
            ],
            onChanged: busy ? null : (value) => setState(() => reason = value),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: details,
            enabled: !busy,
            minLines: 3,
            maxLines: 6,
            maxLength: 2000,
            decoration: const InputDecoration(labelText: 'What happened?'),
          ),
          if (notice != null) Semantics(liveRegion: true, child: Text(notice!)),
        ],
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: busy ? null : send,
          child: const Text('Send report'),
        ),
      ],
    );
  }
}
