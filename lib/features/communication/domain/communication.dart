class OrderMessage {
  const OrderMessage({
    required this.id,
    required this.senderId,
    required this.body,
    required this.sequence,
    required this.createdAt,
    this.photos = const [],
  });
  final String id, senderId, body, createdAt;
  final int sequence;

  /// Private storage paths.
  final List<String> photos;
}

/// One row of the Messages tab.
class Conversation {
  const Conversation({
    required this.orderId,
    required this.otherName,
    required this.product,
    required this.status,
    required this.lastSequence,
    required this.lastText,
    required this.lastAt,
    required this.unread,
  });
  final String orderId, otherName, product, status, lastText, lastAt;
  final int lastSequence, unread;
}

class ConversationDetails {
  const ConversationDetails({
    required this.otherName,
    required this.product,
    required this.reference,
    required this.status,
    required this.canSend,
    required this.blockedByMe,
    required this.unread,
  });
  final String otherName, product, reference, status;
  final bool canSend, blockedByMe;
  final int unread;
}

/// What the list shows for the newest message.
String messagePreview(String body, int photos, {required bool mine}) {
  final text = body.isNotEmpty
      ? body
      : photos == 1
      ? 'Photo'
      : '$photos photos';
  return mine ? 'You: $text' : text;
}

/// Adds [more] to [known] without repeats, oldest first.
List<OrderMessage> mergeMessages(
  List<OrderMessage> known,
  List<OrderMessage> more,
) =>
    ({
          for (final message in [...known, ...more]) message.sequence: message,
        }.entries.toList()..sort((a, b) => a.key.compareTo(b.key)))
        .map((entry) => entry.value)
        .toList();

class OrderNotification {
  const OrderNotification({
    required this.id,
    required this.orderId,
    required this.kind,
    required this.body,
    required this.createdAt,
    required this.read,
    required this.sequence,
  });
  final String id, orderId, kind, body, createdAt;
  final bool read;
  final int sequence;
}

class CommunicationFailure implements Exception {
  const CommunicationFailure(this.message);
  final String message;
}

typedef OrderReview = ({int rating, String body, bool hidden});
