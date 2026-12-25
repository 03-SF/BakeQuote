import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/config/backend_config.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_models.dart';
import '../domain/safety.dart';

const reportPageSize = 30;

class SafetyFailure implements Exception {
  const SafetyFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

String safetyError(Object error) => error is SafetyFailure
    ? error.message
    : 'Could not reach the server. Check your connection and try again.';

class SafetyRepository {
  SafetyRepository(this.client, this.userId);
  final SupabaseClient client;
  final String userId;

  Future<dynamic> _rpc(String name, [Map<String, dynamic>? params]) async {
    void session() {
      if (client.auth.currentUser?.id != userId) {
        throw const SafetyFailure('Session changed. Sign in again.');
      }
    }

    session();
    try {
      final result = await client.rpc(name, params: params);
      session();
      return result;
    } on PostgrestException catch (error) {
      throw SafetyFailure(switch (error.code) {
        'BQ002' => 'You already reported this order. We are looking at it.',
        '42501' => 'You cannot do this with this account.',
        '22023' || '23514' => 'This is not possible. Check what you entered.',
        _ => 'Something went wrong. Try again.',
      });
    }
  }

  Future<void> report(String orderId, String reason, String body) async {
    await _rpc('report_order', {
      'p_order_id': orderId,
      'p_category': reason,
      'p_body': body.trim(),
    });
  }

  Future<List<BlockedPerson>> blocked() async => [
    for (final row in await _rpc('list_blocked_people'))
      BlockedPerson(row['user_id'], row['name'], row['blocked_at']),
  ];

  Future<void> unblock(String id) async {
    await _rpc('unblock_person', {'p_user_id': id});
  }

  Future<bool> isOperator() async => await _rpc('is_operator') as bool;

  Future<List<ReportSummary>> reports({
    required bool resolved,
    int? before,
  }) async => [
    for (final row in await _rpc('list_reports', {
      'p_resolved': resolved,
      'p_before': before,
      'p_limit': reportPageSize,
    }))
      ReportSummary(
        id: row['id'],
        sequence: row['sequence'],
        reason: row['category'],
        body: row['body'],
        createdAt: row['created_at'],
        reference: row['reference'],
        reporter: row['reporter'],
      ),
  ];

  Future<ReportDetails> details(String id) async {
    final row = await _rpc('report_details', {'p_report_id': id});
    ReportParty party(Map<String, dynamic> value) =>
        (name: value['name'] ?? '', suspended: value['suspended'] as bool);
    final review = row['review'];
    return ReportDetails(
      reason: row['category'],
      body: row['body'],
      resolved: row['status'] == 'resolved',
      createdAt: row['created_at'],
      reporter: row['reporter'],
      reference: row['reference'],
      productName: row['product_name'] ?? '',
      orderStatus: row['order_status'],
      customer: party(row['customer']),
      baker: party(row['baker']),
      review: review == null
          ? null
          : (
              rating: review['rating'] as int,
              body: review['body'] as String,
              hidden: review['hidden'] as bool,
            ),
      messages: [
        for (final m in row['messages'])
          (
            from: m['from'] as String,
            body: m['body'] as String,
            photos: m['photos'] as int,
            at: m['created_at'] as String,
          ),
      ],
      actions: [
        for (final a in row['actions'])
          (
            action: a['action'] as String,
            note: a['note'] as String,
            at: a['created_at'] as String,
          ),
      ],
    );
  }

  Future<void> act(String reportId, String action, String note) async {
    await _rpc('act_on_report', {
      'p_report_id': reportId,
      'p_action': action,
      'p_note': note.trim(),
    });
  }
}

final safetyRepositoryProvider = Provider.autoDispose<SafetyRepository>((ref) {
  final session = ref.watch(
    authControllerProvider.select(
      (s) => (signedIn: s.phase == AuthPhase.signedIn, user: s.identity?.id),
    ),
  );
  if (ref.watch(backendConfigProvider).isPreview || !session.signedIn) {
    throw const SafetyFailure('Sign in again.');
  }
  return SafetyRepository(ref.watch(supabaseClientProvider), session.user!);
}, retry: (_, _) => null);

final blockedPeopleProvider = FutureProvider.autoDispose<List<BlockedPerson>>(
  (ref) => ref.watch(safetyRepositoryProvider).blocked(),
  retry: (_, _) => null,
);
final isOperatorProvider = FutureProvider.autoDispose<bool>(
  (ref) => ref.watch(safetyRepositoryProvider).isOperator(),
  retry: (_, _) => null,
);
final reportsProvider = FutureProvider.autoDispose
    .family<List<ReportSummary>, ({bool resolved, int? before})>(
      (ref, page) => ref
          .watch(safetyRepositoryProvider)
          .reports(resolved: page.resolved, before: page.before),
      retry: (_, _) => null,
    );
final reportDetailsProvider = FutureProvider.autoDispose
    .family<ReportDetails, String>(
      (ref, id) => ref.watch(safetyRepositoryProvider).details(id),
      retry: (_, _) => null,
    );
