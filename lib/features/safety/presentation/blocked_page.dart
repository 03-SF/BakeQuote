import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/dates.dart';
import '../../communication/application/live_updates.dart';
import '../data/safety_repository.dart';
import '../domain/safety.dart';

class BlockedPage extends ConsumerStatefulWidget {
  const BlockedPage({super.key});
  @override
  ConsumerState<BlockedPage> createState() => _BlockedPageState();
}

class _BlockedPageState extends ConsumerState<BlockedPage> {
  String? notice, busy;

  Future<void> unblock(BlockedPerson person) async {
    setState(() {
      busy = person.id;
      notice = null;
    });
    try {
      await ref.read(safetyRepositoryProvider).unblock(person.id);
      if (!mounted) return;
      ref.invalidate(blockedPeopleProvider);
      ref.invalidate(conversationDetailsProvider);
      setState(() => notice = '${person.name} is no longer blocked.');
    } catch (error) {
      if (mounted) setState(() => notice = safetyError(error));
    } finally {
      if (mounted) setState(() => busy = null);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Blocked people')),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const Text(
              'You and a blocked person cannot send each other messages or new requests. To block someone, open your messages with them.',
            ),
            const SizedBox(height: 16),
            if (notice != null)
              Semantics(liveRegion: true, child: Text(notice!)),
            ...ref
                .watch(blockedPeopleProvider)
                .when(
                  skipLoadingOnRefresh: true,
                  loading: () => const [LinearProgressIndicator()],
                  error: (error, _) => [
                    Text(safetyError(error)),
                    TextButton(
                      onPressed: () => ref.invalidate(blockedPeopleProvider),
                      child: const Text('Retry'),
                    ),
                  ],
                  data: (people) => [
                    if (people.isEmpty) const Text('You have blocked nobody.'),
                    for (final person in people)
                      Card(
                        child: ListTile(
                          title: Text(person.name),
                          subtitle: Text('Since ${momentLabel(person.since)}'),
                          trailing: TextButton(
                            onPressed: busy == null
                                ? () => unblock(person)
                                : null,
                            child: Text(
                              'Unblock',
                              semanticsLabel: 'Unblock ${person.name}',
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
          ],
        ),
      ),
    ),
  );
}
