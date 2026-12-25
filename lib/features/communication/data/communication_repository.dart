import 'dart:typed_data';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../../../core/config/backend_config.dart';
import '../../../core/media/image_validation.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_models.dart';
import '../domain/communication.dart';

const messagePageSize = 50,
    conversationPageSize = 30,
    notificationPageSize = 30;
const _bucket = 'conversation-attachments';

/// Numbers shown as badges in the navigation bar.
typedef UnreadCounts = ({int messages, int notifications});

class CommunicationRepository {
  CommunicationRepository(this.client, this.userId);
  final SupabaseClient client;
  final String userId;

  void _session() {
    if (client.auth.currentUser?.id != userId) {
      throw const CommunicationFailure('Session changed. Sign in again.');
    }
  }

  Future<dynamic> _rpc(String name, Map<String, dynamic> params) async {
    _session();
    try {
      final result = await client.rpc(name, params: params);
      _session();
      return result;
    } on PostgrestException catch (error) {
      throw CommunicationFailure(switch (error.code) {
        '42501' => 'Messaging is unavailable for this order.',
        '23514' => 'This communication action is no longer available.',
        '22023' => 'Check the message and try again.',
        _ => 'Could not complete the communication action. Retry.',
      });
    }
  }

  String newMessageId() => const Uuid().v4();

  /// Messages oldest first: the newest [messagePageSize], or the page before
  /// the sequence [before], or everything sent after [after].
  Future<List<OrderMessage>> messages(
    String orderId, {
    int? before,
    int? after,
  }) async {
    _session();
    var query = client
        .from('order_messages')
        .select('id,sender_id,body,attachment_paths,sequence,created_at')
        .eq('order_id', orderId);
    if (before != null) query = query.lt('sequence', before);
    if (after != null) query = query.gt('sequence', after);
    final rows = await query
        .order('sequence', ascending: after != null)
        .limit(messagePageSize);
    _session();
    return mergeMessages(const [], [
      for (final row in rows)
        OrderMessage(
          id: row['id'],
          senderId: row['sender_id'],
          body: row['body'],
          sequence: row['sequence'],
          createdAt: row['created_at'],
          photos: List<String>.from(row['attachment_paths']),
        ),
    ]);
  }

  Future<List<Conversation>> conversations({int? before}) async {
    final rows = await _rpc('list_conversations', {
      'p_before': before,
      'p_limit': conversationPageSize,
    });
    return [
      for (final row in rows)
        Conversation(
          orderId: row['order_id'],
          otherName: row['other_name'] ?? '',
          product: row['product_name'] ?? '',
          status: row['status'],
          lastSequence: row['last_sequence'],
          lastText: messagePreview(
            row['last_body'],
            row['last_photos'],
            mine: row['last_mine'],
          ),
          lastAt: row['last_at'],
          unread: row['unread'],
        ),
    ];
  }

  Future<ConversationDetails> details(String orderId) async {
    final row = await _rpc('conversation_details', {'p_order_id': orderId});
    return ConversationDetails(
      otherName: row['other_name'] ?? '',
      product: row['product_name'] ?? '',
      reference: row['reference'],
      status: row['status'],
      canSend: row['can_send'],
      blockedByMe: row['blocked_by_me'],
      unread: row['unread'],
    );
  }

  Future<UnreadCounts> unread() async {
    final row = await _rpc('unread_counts', const {});
    return (
      messages: row['messages'] as int,
      notifications: row['notifications'] as int,
    );
  }

  /// Uploads a photo that [send] can then attach. Returns its private path.
  Future<String> uploadPhoto(String orderId, Uint8List bytes) async {
    final kind = validateImage(bytes);
    final path = await _rpc('new_message_upload', {
      'p_order_id': orderId,
      'p_extension': kind.extension,
    });
    try {
      await client.storage
          .from(_bucket)
          .uploadBinary(
            path,
            bytes,
            fileOptions: FileOptions(contentType: kind.mime, upsert: false),
          );
    } on StorageException {
      await discardPhoto(path);
      throw const CommunicationFailure('Could not upload the photo. Retry.');
    }
    return path;
  }

  /// Best effort: an unsent photo is private to its uploader either way.
  Future<void> discardPhoto(String path) async {
    try {
      await client.storage.from(_bucket).remove([path]);
      await _rpc('discard_message_upload', {'p_path': path});
    } catch (_) {}
  }

  Future<String> photoUrl(String path) async {
    _session();
    return client.storage.from(_bucket).createSignedUrl(path, 300);
  }

  /// Repeating the call with the same [messageId] never sends it twice.
  Future<void> send(
    String orderId, {
    required String messageId,
    required String body,
    List<String> photos = const [],
  }) async {
    await _rpc('send_order_message', {
      'p_order_id': orderId,
      'p_client_message_id': messageId,
      'p_body': body,
      'p_attachment_paths': photos,
    });
  }

  Future<void> markRead(String orderId, int sequence) async {
    await _rpc('mark_order_messages_read', {
      'p_order_id': orderId,
      'p_sequence': sequence,
    });
  }

  Future<void> block(String orderId) async {
    await _rpc('block_order_participant', {'p_order_id': orderId});
  }

  Future<void> review(String orderId, int rating, String body) async {
    await _rpc('submit_order_review', {
      'p_order_id': orderId,
      'p_rating': rating,
      'p_body': body.trim(),
    });
  }

  /// The review of this order, or null.
  Future<OrderReview?> reviewOf(String orderId) async {
    _session();
    final row = await client
        .from('order_reviews')
        .select('rating,body,hidden_at')
        .eq('order_id', orderId)
        .maybeSingle();
    _session();
    return row == null
        ? null
        : (
            rating: row['rating'] as int,
            body: row['body'] as String,
            hidden: row['hidden_at'] != null,
          );
  }

  /// Order updates, newest first. Chat messages are in [conversations].
  Future<List<OrderNotification>> notifications({int? before}) async {
    _session();
    var query = client
        .from('notifications')
        .select('id,order_id,kind,body,created_at,read_at,sequence')
        .neq('kind', 'message');
    if (before != null) query = query.lt('sequence', before);
    final rows = await query.order('sequence').limit(notificationPageSize);
    _session();
    return [
      for (final row in rows)
        OrderNotification(
          id: row['id'],
          orderId: row['order_id'] ?? '',
          kind: row['kind'],
          body: row['body'],
          createdAt: row['created_at'],
          read: row['read_at'] != null,
          sequence: row['sequence'],
        ),
    ];
  }

  /// Marks the updates of one order as read, or all of them.
  Future<void> markNotificationsRead([String? orderId]) async {
    await _rpc('mark_notifications_read', {'p_order_id': orderId});
  }

  Future<void> registerDevice(String token, String platform) async {
    await _rpc('register_push_device', {
      'p_token': token,
      'p_platform': platform,
    });
  }
}

final communicationRepositoryProvider =
    FutureProvider.autoDispose<CommunicationRepository>((ref) async {
      final auth = ref.watch(authControllerProvider);
      final config = ref.watch(backendConfigProvider);
      if (config.isPreview ||
          auth.phase != AuthPhase.signedIn ||
          auth.identity == null) {
        throw const CommunicationFailure('Sign in to use order messaging.');
      }
      return CommunicationRepository(
        ref.read(supabaseClientProvider),
        auth.identity!.id,
      );
    });

final photoUrlProvider = FutureProvider.autoDispose.family<String, String>(
  (ref, path) async =>
      (await ref.watch(communicationRepositoryProvider.future)).photoUrl(path),
  retry: (_, _) => null,
);
