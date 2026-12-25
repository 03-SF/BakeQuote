import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/communication_repository.dart';
import '../domain/communication.dart';

class OrderReviewPanel extends ConsumerStatefulWidget {
  const OrderReviewPanel({required this.orderId, super.key});
  final String orderId;

  @override
  ConsumerState<OrderReviewPanel> createState() => _OrderReviewPanelState();
}

class _OrderReviewPanelState extends ConsumerState<OrderReviewPanel> {
  final body = TextEditingController();
  int rating = 5;
  bool busy = false;
  String? message;

  @override
  void dispose() {
    body.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (busy) return;
    setState(() {
      busy = true;
      message = null;
    });
    try {
      await (await ref.read(
        communicationRepositoryProvider.future,
      )).review(widget.orderId, rating, body.text);
      if (mounted) setState(() => message = 'Review submitted.');
    } catch (error) {
      if (mounted) {
        setState(
          () => message = error is CommunicationFailure
              ? error.message
              : 'Could not submit the review.',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text('Review this order', style: Theme.of(context).textTheme.titleLarge),
      DropdownButtonFormField<int>(
        initialValue: rating,
        items: [
          for (var value = 5; value >= 1; value--)
            DropdownMenuItem(value: value, child: Text('$value / 5')),
        ],
        onChanged: busy ? null : (value) => setState(() => rating = value!),
        decoration: const InputDecoration(labelText: 'Rating'),
      ),
      TextField(
        controller: body,
        maxLength: 2000,
        maxLines: 3,
        decoration: const InputDecoration(labelText: 'Optional review'),
      ),
      FilledButton.tonal(
        onPressed: busy ? null : submit,
        child: const Text('Submit review'),
      ),
      if (message != null) Text(message!),
    ],
  );
}
