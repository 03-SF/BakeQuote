import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../../../core/config/backend_config.dart';
import '../../../core/live_changes.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_models.dart';
import '../domain/baker_operations.dart';

class BakerOperationsFailure implements Exception {
  const BakerOperationsFailure(this.message);
  final String message;
}

class BakerOperationsRepository {
  BakerOperationsRepository(this.client, this.userId, this.businessId);
  final SupabaseClient client;
  final String userId, businessId;

  void _session() {
    if (client.auth.currentUser?.id != userId) {
      throw const BakerOperationsFailure('Session changed. Sign in again.');
    }
  }

  Future<dynamic> _rpc(
    String name,
    Map<String, dynamic> params, {
    String? unavailable,
  }) async {
    _session();
    try {
      final result = await client.rpc(name, params: params);
      _session();
      return result;
    } on PostgrestException catch (error) {
      throw BakerOperationsFailure(switch (error.code) {
        '40001' => 'This screen is stale. Reload before trying again.',
        '23514' =>
          unavailable ?? 'The requested operational change is not available.',
        'quota_reached' => 'The monthly confirmation limit has been reached.',
        '42501' => 'You do not have access to this bakery.',
        '22023' => error.message,
        _ => 'Could not complete the bakery operation. Retry the request.',
      });
    }
  }

  Future<BakerDay> today([String? date]) async {
    final result = await _rpc('baker_today', {
      'p_business_id': businessId,
      'p_date': date,
    });
    return BakerDay(
      date: result['date'] ?? '',
      timezone: result['timezone'] ?? '',
      pending: result['pending'] ?? 0,
      active: result['active'] ?? true,
      orders: [
        for (final row in result['orders'] ?? <dynamic>[])
          BakerOrderSummary(
            id: row['id'],
            reference: row['reference'],
            status: row['status'],
            date: row['snapshot']['service_date'],
            name: row['snapshot']['contact_name'] ?? 'Manual customer',
            totalPaisa: row['total_paisa'],
            receivedPaisa: row['advance_paisa'] ?? 0,
            product: row['snapshot']['product_name'] ?? '',
            dueTime: row['due_time'],
          ),
      ],
    );
  }

  Future<void> addNote(String orderId, String body) async {
    await _rpc('add_order_private_note', {
      'p_order_id': orderId,
      'p_body': body,
    });
  }

  /// Replaces the recorded total; it does not add to it.
  Future<void> recordAdvance(String orderId, int amountPaisa) async {
    await _rpc('record_order_advance', {
      'p_order_id': orderId,
      'p_amount_paisa': amountPaisa,
    });
  }

  String newOperationId() => const Uuid().v4();

  /// Repeating the call with the same [operationId] never adds a second order.
  Future<void> addManualOrder({
    required String operationId,
    required String name,
    required String phone,
    required DateTime date,
    required int totalPaisa,
    String product = '',
    String notes = '',
    bool acknowledgeLeadTime = false,
  }) async {
    await _rpc(
      'add_manual_order',
      {
        'p_business_id': businessId,
        'p_name': name,
        'p_phone': phone,
        'p_snapshot': {
          'product_name': product.isEmpty ? 'Manual order' : product,
          'instructions': notes,
        },
        'p_total_paisa': totalPaisa,
        'p_service_date': date.toIso8601String().substring(0, 10),
        'p_operation_id': operationId,
        'p_acknowledge_lead_time': acknowledgeLeadTime,
      },
      unavailable:
          'This date is blocked, full, or sooner than your lead time. Choose another date, or allow a sooner one below.',
    );
  }

  /// Dates with orders among the [days] days from [start].
  Future<Map<String, OrderDay>> orderDays(String start, int days) async {
    final rows = await _rpc('baker_order_days', {
      'p_business_id': businessId,
      'p_start': start,
      'p_days': days,
    });
    return {
      for (final row in rows)
        row['day'] as String: (booked: row['booked'], pending: row['pending']),
    };
  }

  /// Adds a contact, or changes the one with [id].
  Future<void> saveContact({
    String? id,
    required String name,
    required String phone,
    String notes = '',
  }) async {
    await _rpc('save_baker_contact', {
      'p_business_id': businessId,
      'p_id': id,
      'p_name': name,
      'p_phone': phone,
      'p_notes': notes,
    });
  }

  Future<void> deleteContact(String id) async {
    await _rpc('delete_baker_contact', {'p_id': id});
  }

  /// Up to 100 contacts, by name.
  Future<List<BakerContact>> contacts({String search = ''}) async {
    final rows = await _rpc('find_baker_contacts', {
      'p_business_id': businessId,
      'p_search': search,
    });
    return [
      for (final row in rows)
        BakerContact(
          row['id'],
          row['display_name'],
          row['phone_normalized'],
          row['notes'],
        ),
    ];
  }
}

final bakerOperationsRepositoryProvider =
    FutureProvider.autoDispose<BakerOperationsRepository>((ref) async {
      final auth = ref.watch(authControllerProvider);
      final config = ref.watch(backendConfigProvider);
      if (config.isPreview ||
          auth.phase != AuthPhase.signedIn ||
          auth.profile?.businessId == null) {
        throw const BakerOperationsFailure('Sign in as the bakery owner.');
      }
      return BakerOperationsRepository(
        ref.read(supabaseClientProvider),
        auth.identity!.id,
        auth.profile!.businessId!,
      );
    });

final bakerTodayProvider = FutureProvider.autoDispose.family<BakerDay, String?>(
  (ref, date) async {
    ref.watch(liveChangesProvider.select((c) => c.orders));
    final repo = await ref.watch(bakerOperationsRepositoryProvider.future);
    return repo.today(date);
  },
);

final bakerOrderDaysProvider = FutureProvider.autoDispose
    .family<Map<String, OrderDay>, ({String start, int days})>((
      ref,
      range,
    ) async {
      ref.watch(liveChangesProvider.select((c) => c.orders));
      return (await ref.watch(
        bakerOperationsRepositoryProvider.future,
      )).orderDays(range.start, range.days);
    }, retry: (_, _) => null);

final bakerContactsProvider = FutureProvider.autoDispose
    .family<List<BakerContact>, String>(
      (ref, search) async => (await ref.watch(
        bakerOperationsRepositoryProvider.future,
      )).contacts(search: search),
      retry: (_, _) => null,
    );
