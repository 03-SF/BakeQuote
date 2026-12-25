import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/dates.dart';
import '../application/discovery_controller.dart';
import '../data/discovery_repository.dart' show reviewPageSize;
import '../domain/discovery.dart';

/// Five stars, read out as "4.5 out of 5".
class Stars extends StatelessWidget {
  const Stars(this.rating, {super.key});
  final num rating;
  @override
  Widget build(BuildContext context) => Semantics(
    label: '$rating out of 5',
    excludeSemantics: true,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var star = 1; star <= 5; star++)
          Icon(
            rating >= star - 0.25
                ? Icons.star
                : rating >= star - 0.75
                ? Icons.star_half
                : Icons.star_border,
            size: 20,
            color: Theme.of(context).colorScheme.primary,
          ),
      ],
    ),
  );
}

class BakeryReviews extends ConsumerStatefulWidget {
  const BakeryReviews({required this.bakery, super.key});
  final Bakery bakery;
  @override
  ConsumerState<BakeryReviews> createState() => _BakeryReviewsState();
}

class _BakeryReviewsState extends ConsumerState<BakeryReviews> {
  List<int?> cursors = [null];

  @override
  Widget build(BuildContext context) {
    final bakery = widget.bakery;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Reviews', style: Theme.of(context).textTheme.titleLarge),
        if (bakery.reviewCount == 0)
          const Text('No reviews yet.')
        else
          for (final (index, before) in cursors.indexed)
            ...ref
                .watch(
                  bakeryReviewsProvider((code: bakery.code, before: before)),
                )
                .when(
                  loading: () => const [LinearProgressIndicator()],
                  error: (_, _) => [
                    TextButton(
                      onPressed: () => ref.invalidate(bakeryReviewsProvider),
                      child: const Text('Could not load reviews. Retry'),
                    ),
                  ],
                  data: (reviews) => [
                    for (final review in reviews)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Stars(review.rating),
                            if (review.body.isNotEmpty) Text(review.body),
                            Text(
                              '${review.productName} · ${dayLabel(review.createdAt)}',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    if (index == cursors.length - 1 &&
                        reviews.length == reviewPageSize)
                      TextButton(
                        onPressed: () => setState(
                          () => cursors = [...cursors, reviews.last.sequence],
                        ),
                        child: const Text('Show more reviews'),
                      ),
                  ],
                ),
      ],
    );
  }
}
