import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import '../../../core/dates.dart';
import '../../../core/live_changes.dart';
import '../../../core/media/image_validation.dart';
import '../../auth/application/auth_controller.dart';
import '../../safety/data/safety_repository.dart';
import '../../safety/presentation/report_dialog.dart';
import '../application/live_updates.dart';
import '../data/communication_repository.dart';
import '../domain/communication.dart';
import 'messages_page.dart' show errorText;

const _maxPhotos = 3;

/// A photo chosen for the next message. [path] is set once it is uploaded.
class _ChosenPhoto {
  _ChosenPhoto(this.bytes);
  final Uint8List bytes;
  String? path;
}

class ChatPage extends ConsumerStatefulWidget {
  const ChatPage(this.orderId, {super.key});
  final String orderId;
  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage> {
  final composer = TextEditingController();
  final photos = <_ChosenPhoto>[];
  bool busy = false;
  String? notice;
  int read = 0;

  // Kept while the same message is retried, so a lost reply cannot send it twice.
  String? messageId;
  String attempted = '';

  @override
  void dispose() {
    composer.dispose();
    super.dispose();
  }

  Future<CommunicationRepository> get repository =>
      ref.read(communicationRepositoryProvider.future);

  Future<void> run(
    String failure,
    Future<void> Function(CommunicationRepository) action,
  ) async {
    if (busy) return;
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      await action(await repository);
    } catch (error) {
      if (mounted) {
        setState(
          () => notice = error is ImageValidationFailure
              ? error.message
              : errorText(error, failure),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> send() => run('Could not send. Retry.', (repository) async {
    final body = composer.text.trim();
    if (body.isEmpty && photos.isEmpty) return;
    for (final photo in photos) {
      photo.path ??= await repository.uploadPhoto(widget.orderId, photo.bytes);
    }
    final paths = [for (final photo in photos) photo.path!];
    final content = [body, ...paths].join('\n');
    if (messageId == null || attempted != content) {
      messageId = repository.newMessageId();
      attempted = content;
    }
    await repository.send(
      widget.orderId,
      messageId: messageId!,
      body: body,
      photos: paths,
    );
    if (!mounted) return;
    messageId = null;
    // Keep anything typed while this message was on its way.
    if (composer.text.trim() == body) composer.clear();
    photos.clear();
    ref.read(liveChangesProvider.notifier).message(widget.orderId);
  });

  Future<void> addPhoto() => run('Could not open the photo.', (_) async {
    // Phone photos are often larger than the 5 MB limit.
    final chosen = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      maxWidth: 2048,
      maxHeight: 2048,
      imageQuality: 85,
    );
    if (chosen == null) return;
    final bytes = await chosen.readAsBytes();
    validateImage(bytes);
    if (mounted) setState(() => photos.add(_ChosenPhoto(bytes)));
  });

  Future<void> removePhoto(_ChosenPhoto photo) async {
    setState(() => photos.remove(photo));
    if (photo.path != null) await (await repository).discardPhoto(photo.path!);
  }

  Future<void> report() async {
    final sent = await showReportDialog(context, widget.orderId);
    if (sent && mounted) {
      setState(
        () => notice = 'Report sent. You get a notification once we looked.',
      );
    }
  }

  Future<void> block() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Block this person?'),
        content: const Text(
          'You will not get messages or new requests from each other. Your current orders stay as they are. You can unblock them in Account.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Block'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    await run('Could not block this person.', (repository) async {
      await repository.block(widget.orderId);
      ref.invalidate(conversationDetailsProvider);
      ref.invalidate(blockedPeopleProvider);
    });
  }

  /// Opening the conversation, or being in it when a message arrives, reads it.
  void markRead(List<OrderMessage> messages, String me) {
    final incoming = messages.where((m) => m.senderId != me).lastOrNull;
    if (incoming == null || incoming.sequence <= read) return;
    final previous = read;
    read = incoming.sequence;
    unawaited(() async {
      try {
        await (await repository).markRead(widget.orderId, incoming.sequence);
        if (!mounted) return;
        ref.invalidate(unreadProvider);
        ref.invalidate(conversationsProvider);
        ref.invalidate(conversationDetailsProvider(widget.orderId));
      } catch (_) {
        read = previous;
      }
    }());
  }

  @override
  Widget build(BuildContext context) {
    final me = ref.watch(authControllerProvider).identity?.id ?? '';
    final details = ref
        .watch(conversationDetailsProvider(widget.orderId))
        .value;
    final chat = ref.watch(chatProvider(widget.orderId));
    if (chat.hasValue) markRead(chat.requireValue.messages, me);
    return Scaffold(
      appBar: AppBar(
        title: Text(details?.otherName ?? 'Messages'),
        actions: [
          PopupMenuButton<VoidCallback>(
            tooltip: 'Report or block',
            enabled: !busy,
            onSelected: (action) => action(),
            itemBuilder: (context) => [
              PopupMenuItem(value: report, child: const Text('Report')),
              if (details?.blockedByMe == false)
                PopupMenuItem(value: block, child: const Text('Block')),
            ],
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (details != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text('${details.product} · ${details.reference}'),
                  ),
                Expanded(
                  child: chat.when(
                    skipLoadingOnReload: true,
                    loading: () =>
                        const Center(child: CircularProgressIndicator()),
                    error: (error, _) => Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(errorText(error, 'Could not load messages.')),
                          TextButton(
                            onPressed: () =>
                                ref.invalidate(chatProvider(widget.orderId)),
                            child: const Text('Retry'),
                          ),
                        ],
                      ),
                    ),
                    data: (value) => _MessageList(
                      value,
                      me: me,
                      loadEarlier: () => run(
                        'Could not load earlier messages.',
                        (_) => ref
                            .read(chatProvider(widget.orderId).notifier)
                            .loadEarlier(),
                      ),
                    ),
                  ),
                ),
                if (notice != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Semantics(liveRegion: true, child: Text(notice!)),
                  ),
                if (details != null && !details.canSend)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      details.blockedByMe
                          ? 'You blocked this person. Nobody can send messages here. You can unblock them in Account.'
                          : 'This conversation is closed. You can still read it.',
                    ),
                  )
                else
                  _composer(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _composer() => Padding(
    padding: const EdgeInsets.all(8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (photos.isNotEmpty)
          Wrap(
            spacing: 8,
            children: [
              for (final photo in photos)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Image.memory(
                      photo.bytes,
                      height: 64,
                      width: 64,
                      fit: BoxFit.cover,
                      semanticLabel: 'Photo to send',
                    ),
                    IconButton(
                      tooltip: 'Remove photo',
                      onPressed: busy ? null : () => removePhoto(photo),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
            ],
          ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            IconButton(
              tooltip: 'Add photo',
              onPressed: busy || photos.length >= _maxPhotos ? null : addPhoto,
              icon: const Icon(Icons.add_photo_alternate_outlined),
            ),
            Expanded(
              child: TextField(
                controller: composer,
                maxLength: 4000,
                minLines: 1,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: 'Message',
                  counterText: '',
                ),
              ),
            ),
            IconButton(
              tooltip: 'Send message',
              onPressed: busy ? null : send,
              icon: busy
                  ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.send),
            ),
          ],
        ),
      ],
    ),
  );
}

class _MessageList extends StatelessWidget {
  const _MessageList(this.chat, {required this.me, required this.loadEarlier});
  final ChatMessages chat;
  final String me;
  final VoidCallback loadEarlier;

  @override
  Widget build(BuildContext context) {
    final messages = chat.messages;
    if (messages.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'No messages yet. Say hello.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    // Reversed, so the newest message stays in view above the text box.
    return SelectionArea(
      child: ListView.builder(
        reverse: true,
        padding: const EdgeInsets.all(16),
        itemCount: messages.length + (chat.hasEarlier ? 1 : 0),
        itemBuilder: (context, index) => index == messages.length
            ? TextButton(
                onPressed: loadEarlier,
                child: const Text('Show earlier messages'),
              )
            : _Bubble(
                messages[messages.length - 1 - index],
                mine: messages[messages.length - 1 - index].senderId == me,
              ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble(this.message, {required this.mine});
  final OrderMessage message;
  final bool mine;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Align(
      alignment: mine
          ? AlignmentDirectional.centerEnd
          : AlignmentDirectional.centerStart,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * .8,
        ),
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: mine
              ? theme.colorScheme.secondaryContainer
              : theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final path in message.photos) _ChatPhoto(path),
            if (message.body.isNotEmpty) Text(message.body),
            Text(
              mine
                  ? 'You · ${momentLabel(message.createdAt)}'
                  : momentLabel(message.createdAt),
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

class _ChatPhoto extends ConsumerWidget {
  const _ChatPhoto(this.path);
  final String path;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final retry = TextButton(
      onPressed: () => ref.invalidate(photoUrlProvider(path)),
      child: const Text('Photo unavailable. Retry'),
    );
    Widget picture(String url, {double? height}) => Image.network(
      url,
      height: height,
      fit: BoxFit.contain,
      semanticLabel: 'Photo',
      errorBuilder: (_, _, _) => retry,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: ref
          .watch(photoUrlProvider(path))
          .when(
            loading: () => const SizedBox(
              height: 180,
              width: 180,
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (_, _) => retry,
            data: (url) => InkWell(
              onTap: () => showDialog<void>(
                context: context,
                builder: (context) => Dialog.fullscreen(
                  child: Scaffold(
                    appBar: AppBar(title: const Text('Photo')),
                    body: InteractiveViewer(
                      maxScale: 5,
                      child: Center(child: picture(url)),
                    ),
                  ),
                ),
              ),
              child: picture(url, height: 180),
            ),
          ),
    );
  }
}
