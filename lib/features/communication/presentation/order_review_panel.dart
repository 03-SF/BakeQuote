import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../discovery/presentation/bakery_reviews.dart' show Stars;
import '../application/live_updates.dart';
import '../data/communication_repository.dart';
import '../domain/communication.dart';

/// The review of a delivered order. The customer can write it once; the baker
/// reads it here.
class OrderReviewPanel extends ConsumerStatefulWidget {
  const OrderReviewPanel({
    required this.orderId,
    required this.canWrite,
    super.key,
  });
  final String orderId;
  final bool canWrite;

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
      ref.invalidate(orderReviewProvider(widget.orderId));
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
  Widget build(BuildContext context) => ref
      .watch(orderReviewProvider(widget.orderId))
      .when(
        skipLoadingOnReload: true,
        loading: () => const SizedBox.shrink(),
        error: (_, _) => TextButton(
          onPressed: () => ref.invalidate(orderReviewProvider(widget.orderId)),
          child: const Text('Could not load the review. Retry'),
        ),
        data: (review) => review != null
            ? _written(context, review)
            : widget.canWrite
            ? _form(context)
            : const SizedBox.shrink(),
      );

  Widget _written(BuildContext context, OrderReview review) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          widget.canWrite ? 'Your review' : 'Customer review',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        Stars(review.rating),
        if (review.body.isNotEmpty) Text(review.body),
        if (review.hidden)
          const Text('Our support team hid this review from the bakery page.'),
      ],
    ),
  );

  Widget _form(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text('Review this order', style: Theme.of(context).textTheme.titleLarge),
      const Text(
        'Everyone who opens the bakery page sees it, without your name.',
      ),
      const SizedBox(height: 12),
      DropdownButtonFormField<int>(
        initialValue: rating,
        items: [
          for (var value = 5; value >= 1; value--)
            DropdownMenuItem(value: value, child: Text('$value out of 5')),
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
